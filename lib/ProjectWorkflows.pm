package ProjectWorkflows;
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use File::Spec;
use JSON::PP;
use ProjectScope ();
use Runs ();
use ServitorRunner ();
use StateDB ();
use TelosInterview ();
use TelosObligations ();

my $json = JSON::PP->new->canonical->utf8;
my $db = "$Runs::dir/servitor.sqlite3";
my %event_field = map { $_=>1 } qw(id sequence type version subject publication instance visit approval criteria admission);
sub quote { TelosObligations::quote($_[0]) }
sub project { quote(ProjectScope::key()) }
sub payload { quote($json->encode($_[0])) }

sub configuration {
    my $root = Runs::project();
    my $file = "$root/.servitor/workflows.json";
    return {workflows=>{},entry_points=>{}} unless -f $file;
    my $registry = ServitorRunner::read_record($file);
    die "Invalid project workflow registry\n" unless ref($registry) eq 'HASH'
        && ($registry->{version}//0) eq '1' && ref($registry->{workflows}) eq 'HASH'
        && (!exists $registry->{entry_points} || ref($registry->{entry_points}) eq 'HASH');
    $registry->{entry_points} //= {};
    for my $name (sort keys %{$registry->{workflows}}) {
        my $source = $registry->{workflows}{$name};
        die "Invalid selection '$name'\n" unless TelosObligations::token($name) && TelosObligations::text($source);
        my $path;
        if ($source =~ /\Abuiltin:([a-z0-9][a-z0-9-]*)\z/) {
            $path = "$TelosInterview::root/workflows/$1.json";
        } else {
            die "Workflow path must be relative to the project\n"
                if File::Spec->file_name_is_absolute($source) || $source =~ m{(?:^|/)\.\.(?:/|$)};
            $path = "$root/$source";
        }
        my $artifact = ServitorRunner::read_record($path);
        die "Invalid workflow artifact for '$name'\n" unless ref($artifact) eq 'HASH'
            && ($artifact->{version}//0) eq '1' && TelosObligations::token($artifact->{id})
            && ref($artifact->{definition}) eq 'HASH' && ref($artifact->{policy}) eq 'HASH'
            && ref($artifact->{policy}{states}) eq 'HASH'
            && ref($artifact->{subscriptions} // []) eq 'ARRAY';
        $artifact->{policy}{definition} = $artifact->{id};
        for my $stage (values %{$artifact->{policy}{states}}) {
            die "Invalid workflow stage for '$name'\n" unless ref($stage) eq 'HASH';
            $stage->{executor} = File::Spec->rel2abs($stage->{executor},$root) if defined $stage->{executor};
            if (ref($stage->{effect}) eq 'HASH' && defined $stage->{effect}{adapter}
                && $stage->{effect}{adapter} !~ /\Abuiltin:/) {
                $stage->{effect}{adapter} = File::Spec->rel2abs($stage->{effect}{adapter},$root);
            }
        }
        my %subscription;
        for my $sub (@{$artifact->{subscriptions} // []}) {
            die "Invalid subscription for '$name'\n" unless ref($sub) eq 'HASH'
                && TelosObligations::token($sub->{id}) && !$subscription{$sub->{id}}++
                && ($sub->{event}//'') eq 'telos.spec.published' && ($sub->{version}//0) eq '1'
                && ref($sub->{require} // []) eq 'ARRAY' && ref($sub->{inputs}) eq 'HASH';
            die "Unknown event field in subscription '$sub->{id}'\n"
                if grep { !defined || ref || !$event_field{$_} } (@{$sub->{require} // []},values %{$sub->{inputs}});
            die "Invalid subscription input name\n"
                if grep { !TelosObligations::token($_) } keys %{$sub->{inputs}};
        }
        $registry->{workflows}{$name} = $artifact;
    }
    if (exists $registry->{entry_points}{brief}) {
        my $name = $registry->{entry_points}{brief};
        die "Unknown brief workflow selection\n" unless TelosObligations::token($name) && exists $registry->{workflows}{$name};
    }
    return $registry;
}

sub install {
    my ($artifact) = @_;
    my $definition = $artifact->{id} . '-' . substr(sha256_hex($json->encode($artifact->{definition})),0,24);
    my $file = TelosInterview::refs_file($artifact->{definition});
    TelosInterview::install_definition($definition,1,$file->filename);
    return $definition;
}

sub start_brief {
    my ($id,$refs,$validate) = @_;
    my $project = project();
    my $instance = quote($id);
    my $inputs = payload($refs);
    my ($receipt) = @{StateDB::query($db,"SELECT * FROM workflow_brief_starts
        WHERE project=$project AND instance=$instance;",1)};
    if ($receipt && JSON::PP->new->canonical->encode($refs) ne $receipt->{inputs}) {
        exit 49 if $ENV{SERVITOR_API_ERRORS};
        die "Brief start was already recorded with different inputs\n";
    }
    unless ($receipt) {
        my ($existing) = TelosInterview::rows('workflow','instance','list','--id',$id);
        return if $existing && TelosInterview::is_interview($existing);
        my $registry = configuration();
        my $selection = $registry->{entry_points}{brief};
        return unless defined $selection && ref($registry->{workflows}{$selection});
        my $artifact = $registry->{workflows}{$selection};
        my $definition = install($artifact);
        my $policy = $validate->($definition,$artifact->{policy});
        activate($registry,$validate);
        StateDB::transaction($db,"INSERT INTO instance_policy VALUES($project,$instance," . payload($policy) . ");
            INSERT INTO workflow_brief_starts VALUES($project,$instance," . quote($selection) . ',' . quote($definition) . ",$inputs);");
        $receipt = {definition=>$definition};
    }
    my $file = TelosInterview::refs_file($refs);
    my ($started) = TelosInterview::rows('workflow','instance','start','--definition',$receipt->{definition},'--revision',1,
        '--id',$id,'--refs-file',$file->filename);
    delete $started->{refs};
    $started->{node} = "workflow:$id";
    return $started;
}

sub activate {
    my ($registry,$validate) = @_;
    my $project = project();
    my $rows = StateDB::query($db,"SELECT * FROM workflow_subscriptions WHERE project=$project AND through_sequence IS NULL;",1);
    my %live = map { join('/',@$_{qw(selection subscription)})=>$_ } @$rows;
    my @changes;
    for my $selection (sort keys %{$registry->{workflows}}) {
        my $artifact = $registry->{workflows}{$selection};
        next unless ref($artifact);
        for my $sub (@{$artifact->{subscriptions} // []}) {
            my $key = "$selection/$sub->{id}";
            my $previous = delete $live{$key};
            my $digest = sha256_hex($json->encode([$artifact,$sub]));
            next if $previous && $previous->{digest} eq $digest;
            my $definition = install($artifact);
            my $policy = $validate->($definition,$artifact->{policy});
            my $body = {definition=>$definition,policy=>$policy,subscription=>$sub};
            push @changes, [$selection,$sub->{id},$digest,$body,$previous];
        }
    }
    return unless @changes || keys %live;
    my $frontier = TelosObligations::publication_frontier();
    my $sql = '';
    for my $change (@changes) {
        my ($selection,$subscription,$digest,$body,$previous) = @$change;
        $sql .= "UPDATE workflow_subscriptions SET through_sequence=$frontier WHERE id=$previous->{id};" if $previous;
        my $values = join(',',map { quote($_) } ($selection,$subscription,$digest));
        $sql .= "INSERT INTO workflow_subscriptions(project,selection,subscription,digest,body,cursor)
                 VALUES($project,$values," . payload($body) . ",$frontier);";
    }
    for my $previous (values %live) {
        $sql .= "UPDATE workflow_subscriptions SET through_sequence=$frontier WHERE id=$previous->{id};";
    }
    StateDB::transaction($db,$sql);
}

sub reconcile {
    my ($registry,$validate) = @_;
    activate($registry,$validate);
    my $project = project();
    my $sources = StateDB::query($db,"SELECT * FROM workflow_subscriptions WHERE project=$project
        AND (through_sequence IS NULL OR cursor<through_sequence) ORDER BY id;",1);
    for my $source (@$sources) {
        my $id = $source->{id};
        my $body = JSON::PP->new->decode($source->{body});
        my $sub = $body->{subscription};
        my ($event) = TelosObligations::publication_events($source->{cursor},$source->{through_sequence},1);
        next unless $event;
        my $sequence = $event->{sequence};
        my $missing = grep { !defined $event->{$_} } (@{$sub->{require} // []},values %{$sub->{inputs}});
        my $instance;
        my $sql = '';
        if (!$missing) {
            $instance = 'subscription-' . sha256_hex($json->encode([ProjectScope::key(),@$source{qw(selection subscription)},$event->{id}]));
            my $refs = {map { $_=>$event->{$sub->{inputs}{$_}} } keys %{$sub->{inputs}}};
            $refs->{title} //= $source->{selection};
            $refs->{trigger} = $event->{id};
            $body->{refs} = $refs;
            $sql .= "INSERT INTO instance_policy VALUES($project," . quote($instance) . ',' . payload($body->{policy}) . ");";
        }
        $sql .= "INSERT INTO workflow_subscription_receipts(subscription,sequence,instance,state,detail)
                 VALUES($id,$sequence," . quote($instance) . ',' . quote($missing ? 'ignored' : 'pending')
              . ',' . ($missing ? 'NULL' : payload($body)) . ");
                 UPDATE workflow_subscriptions SET cursor=$sequence WHERE id=$id;";
        StateDB::transaction($db,$sql);
    }
    my ($pending) = @{StateDB::query($db,"SELECT r.* FROM workflow_subscription_receipts r
        JOIN workflow_subscriptions s ON s.id=r.subscription WHERE s.project=$project
        AND (r.state='pending' OR (r.state='blocked' AND r.retry_at<=unixepoch()))
        ORDER BY r.state='blocked',r.sequence,r.subscription LIMIT 1;",1)};
    return unless $pending;
    my $body = JSON::PP->new->decode($pending->{detail});
    my $file = TelosInterview::refs_file($body->{refs});
    my $ok = eval {
        TelosInterview::rows('workflow','instance','start','--definition',$body->{definition},'--revision',1,
            '--id',$pending->{instance},'--refs-file',$file->filename);
        1;
    };
    my $where = "subscription=$pending->{subscription} AND sequence=$pending->{sequence}";
    if (!$ok) {
        my $error = quote($@);
        StateDB::transaction($db,"UPDATE workflow_subscription_receipts
            SET state='blocked',error=$error,retry_at=unixepoch()+5 WHERE $where;");
        return {event=>'subscription_blocked',instance=>$pending->{instance}};
    }
    StateDB::transaction($db,"UPDATE workflow_subscription_receipts
        SET state='started',detail=NULL,error=NULL,retry_at=NULL WHERE $where;");
    return {event=>'subscription_started',instance=>$pending->{instance}};
}

sub receipts {
    my $project = project();
    return () unless -f $db && @{StateDB::query($db,"SELECT name FROM sqlite_master WHERE name='workflow_subscription_receipts';",1)};
    return @{StateDB::query($db,"SELECT s.selection,s.subscription,r.sequence,r.instance,r.state,r.error
        FROM workflow_subscription_receipts r JOIN workflow_subscriptions s ON s.id=r.subscription
        WHERE s.project=$project ORDER BY r.sequence,s.selection,s.subscription;",1)};
}

1;
