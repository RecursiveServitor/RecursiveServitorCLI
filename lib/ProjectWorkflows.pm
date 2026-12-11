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
my %composer_field = map { $_=>1 } qw(text title spec.ref spec.id spec.revision spec.body spec.obligations
    project.delivery_target project.interpreter_provider);
sub quote { TelosObligations::quote($_[0]) }
sub project { quote(ProjectScope::key()) }
sub payload { quote($json->encode($_[0])) }

my %preparers = (
    'telos.delivery' => {
        validate => sub { require Actualization; Actualization::validate_subscription(@_) },
        prepare => sub { require Actualization; Actualization::prepare_subscription($_[0],Actualization::configuration()) },
        started => 'planning_requested',
    },
);

sub artifact {
    my ($source,$root) = @_;
    $root //= Runs::project();
    my $path;
    if ($source =~ /\Abuiltin:([a-z0-9][a-z0-9-]*)\z/) {
        $path = "$TelosInterview::root/workflows/$1.json";
    } else {
        die "Workflow path must be relative to the project\n"
            if File::Spec->file_name_is_absolute($source) || $source =~ m{(?:^|/)\.\.(?:/|$)};
        $path = "$root/$source";
    }
    return normalize_artifact(ServitorRunner::read_record($path),$root,$source);
}

sub normalize_artifact {
    my ($artifact,$root,$name) = @_;
    die "Invalid workflow artifact for '$name'\n" unless ref($artifact) eq 'HASH'
        && ($artifact->{version}//0) eq '1' && TelosObligations::token($artifact->{id})
        && ref($artifact->{definition}) eq 'HASH' && ref($artifact->{policy}) eq 'HASH'
        && ref($artifact->{policy}{states}) eq 'HASH'
        && ref($artifact->{children} // {}) eq 'HASH'
        && ref($artifact->{triggers} // []) eq 'ARRAY'
        && ref($artifact->{subscriptions} // []) eq 'ARRAY';
    my %trigger;
    for my $t (@{$artifact->{triggers} // []}) {
        die "Invalid composer trigger for '$name'\n" unless ref($t) eq 'HASH'
            && TelosObligations::token($t->{id}) && !$trigger{$t->{id}}++
            && ($t->{event}//'') eq 'composer.submitted' && ($t->{version}//0) eq '1'
            && TelosObligations::text($t->{label}) && TelosObligations::text($t->{prompt})
            && ref($t->{attachments} // []) eq 'ARRAY' && @{$t->{attachments} // []} <= 1
            && ref($t->{inputs}) eq 'HASH';
        my $spec = @{$t->{attachments} // []};
        die "Invalid composer attachment for '$name'\n" if $spec && ($t->{attachments}[0] // '') ne 'spec';
        die "Invalid composer input for '$name'\n" if grep {
            !defined || ref || !$composer_field{$_} || (!$spec && /^spec\./)
        } values %{$t->{inputs}};
        die "Composer trigger for '$name' must bind text to a valid input\n"
            unless (grep { $_ eq 'text' } values %{$t->{inputs}})
                && !(grep { !TelosObligations::token($_) } keys %{$t->{inputs}});
    }
    $artifact->{policy}{definition} = $artifact->{id};
    for my $stage (values %{$artifact->{policy}{states}}) {
        die "Invalid workflow stage for '$name'\n" unless ref($stage) eq 'HASH';
        $stage->{executor} = File::Spec->rel2abs($stage->{executor},$root) if defined $stage->{executor};
        if (ref($stage->{effect}) eq 'HASH' && defined $stage->{effect}{adapter}
            && $stage->{effect}{adapter} !~ /\Abuiltin:/) {
            $stage->{effect}{adapter} = File::Spec->rel2abs($stage->{effect}{adapter},$root);
        }
    }
    for my $child (sort keys %{$artifact->{children} // {}}) {
        die "Invalid child selection '$child'\n" unless TelosObligations::token($child);
        normalize_artifact($artifact->{children}{$child},$root,"$name/$child");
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
        next unless exists $sub->{prepare};
        my $operation = ref($sub->{prepare}) eq 'HASH' && $preparers{$sub->{prepare}{operation}//''};
        die "Unknown subscription preparation operation\n" unless $operation;
        $operation->{validate}->($artifact,$sub);
    }
    return $artifact;
}

sub configuration {
    my $root = Runs::project();
    my $registry = registry();
    $registry->{entry_points} //= {};
    for my $name (sort keys %{$registry->{workflows}}) {
        my $source = $registry->{workflows}{$name};
        die "Invalid selection '$name'\n" unless TelosObligations::token($name) && TelosObligations::text($source);
        $registry->{workflows}{$name} = artifact($source,$root);
    }
    if (exists $registry->{entry_points}{brief}) {
        my $name = $registry->{entry_points}{brief};
        die "Unknown brief workflow selection\n" unless TelosObligations::token($name) && exists $registry->{workflows}{$name};
    }
    return $registry;
}

sub recovery_provider { return registry()->{recovery}{provider} // 'codex' }

sub registry {
    my $root = Runs::project();
    my $file = "$root/.servitor/workflows.json";
    my $registry = -f $file ? ServitorRunner::read_record($file) : {version=>1,workflows=>{}};
    die "Invalid project workflow registry\n" unless ref($registry) eq 'HASH'
        && ($registry->{version}//0) eq '1' && (!exists $registry->{workflows} || ref($registry->{workflows}) eq 'HASH')
        && (!exists $registry->{entry_points} || ref($registry->{entry_points}) eq 'HASH');
    $registry->{workflows} //= {};
    if (exists $registry->{recovery}) {
        my $recovery = $registry->{recovery};
        die "Invalid recovery provider in $file\n" unless ref($recovery) eq 'HASH'
            && keys(%$recovery) == 1 && defined($recovery->{provider}) && !ref($recovery->{provider})
            && $recovery->{provider} =~ /\A[a-z0-9]+(?:[-_][a-z0-9]+)*\z/;
    }
    return $registry;
}

sub delivery_selection {
    my ($registry) = @_;
    my @delivery;
    for my $name (sort keys %{$registry->{workflows}}) {
        my $artifact = $registry->{workflows}{$name};
        push @delivery, {selection=>$name,artifact=>$artifact,subscription=>$_}
            for grep { ref($_->{prepare}) eq 'HASH' && $_->{prepare}{operation} eq 'telos.delivery' }
                @{$artifact->{subscriptions} // []};
    }
    die "Select one workflow with delivery authority per project\n" if @delivery > 1;
    return $delivery[0];
}

sub install_definition {
    my ($id,$definition) = @_;
    my $file = TelosInterview::refs_file($definition);
    TelosInterview::install_definition($id,1,$file->filename);
}

sub configured_policy {
    my ($artifact,$validate,$definitions) = @_;
    my $definition = $artifact->{id} . '-' . substr(sha256_hex($json->encode($artifact->{definition})),0,24);
    if ($definitions) {
        $definitions->{$definition} = $artifact->{definition};
    } else {
        install_definition($definition,$artifact->{definition});
    }
    my $policy = $validate->($definition,$artifact->{policy});
    for my $name (sort keys %{$artifact->{children} // {}}) {
        my $child = configured_policy($artifact->{children}{$name},$validate,$definitions);
        $policy->{children}{$name} = $child;
    }
    return $policy;
}

sub pinned_policy {
    my ($id) = @_;
    return unless -f $db;
    my ($row) = @{StateDB::query($db,"SELECT policy FROM instance_policy WHERE project=" . project()
        . ' AND instance=' . quote($id) . ';',1)};
    return $row ? JSON::PP->new->decode($row->{policy}) : undef;
}

sub pin_policy {
    my ($id,$policy) = @_;
    StateDB::transaction($db,"INSERT INTO instance_policy VALUES(" . project() . ',' . quote($id) . ','
        . payload($policy) . ") ON CONFLICT DO NOTHING;");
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
        my $registry = runtime_configuration();
        my $selection = $registry->{entry_points}{brief};
        return unless defined $selection && ref($registry->{workflows}{$selection});
        my $artifact = $registry->{workflows}{$selection};
        my $policy = configured_policy($artifact,$validate);
        my $definition = $policy->{definition};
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

sub composer_configuration {
    my ($registry) = @_;
    my %artifacts = %{$registry->{workflows}};
    my $default = $registry->{entry_points}{composer};
    my $brief = $registry->{entry_points}{brief};
    if (!exists $registry->{entry_points}{composer}) {
        if (defined $brief) {
            my $artifact = $artifacts{$brief};
            my @triggers = @{$artifact->{triggers} // []};
            die "Set entry_points.composer to choose among the brief workflow's triggers\n" if @triggers > 1;
            unless (@triggers) {
                my $bundled = artifact('builtin:telos-interview');
                my $trigger = $bundled->{triggers}[0];
                my %inputs = map { $_=>$trigger->{inputs}{$_} }
                    grep { $trigger->{inputs}{$_} !~ /\A(?:project\.|spec\.obligations\z)/ } keys %{$trigger->{inputs}};
                @triggers = ({%$trigger,label=>$brief,inputs=>\%inputs});
                $artifacts{$brief} = {%$artifact,triggers=>\@triggers};
            }
            $default = {selection=>$brief,trigger=>$triggers[0]{id}};
        } else {
            my $selection = 'builtin:interview';
            $artifacts{$selection} = artifact('builtin:telos-interview');
            $default = {selection=>$selection,trigger=>$artifacts{$selection}{triggers}[0]{id}};
        }
    }
    my @entries;
    for my $selection (keys %artifacts) {
        my $artifact = $artifacts{$selection};
        for my $trigger (@{$artifact->{triggers} // []}) {
            push @entries, {
                selection=>$selection, trigger=>$trigger->{id},
                revision=>sha256_hex($json->encode([$artifact,$trigger])),
                label=>$trigger->{label}, prompt=>$trigger->{prompt}, attachments=>$trigger->{attachments} // [],
                artifact=>$artifact, inputs=>$trigger->{inputs},
            };
        }
    }
    die "Invalid composer default in .servitor/workflows.json\n" unless ref($default) eq 'HASH'
        && keys(%$default) == 2 && grep {
            $_->{selection} eq ($default->{selection} // '') && $_->{trigger} eq ($default->{trigger} // '')
        } @entries;
    @entries = sort { $a->{label} cmp $b->{label} || $a->{selection} cmp $b->{selection}
        || $a->{trigger} cmp $b->{trigger} } @entries;
    return ($default,\@entries);
}

sub composer_catalog {
    my ($default,$entries) = composer_configuration(configuration());
    return {default=>$default,triggers=>[map { my %entry=%$_; delete @entry{qw(artifact inputs)}; \%entry } @$entries]};
}

sub composer_error {
    my ($code,$message) = @_;
    if ($ENV{SERVITOR_API_ERRORS}) { print STDERR "$message\n"; exit $code }
    die "$message\n";
}

sub composer_record {
    my ($where) = @_;
    return StateDB::query($db,"SELECT * FROM workflow_composer_starts WHERE $where;",1)->[0];
}

sub submit_composer {
    my ($request,$validate) = @_;
    my $project = project();
    my $operation = quote($request->{operation_id});
    my $where = "project=$project AND operation=$operation";
    my $record = composer_record($where);
    unless ($record) {
        my ($registry,$entries);
        unless (eval { $registry = runtime_configuration(); (undef,$entries) = composer_configuration($registry); 1 }) {
            my $error = $@;
            chomp $error;
            composer_error(69,$error);
        }
        my ($entry) = grep { $_->{selection} eq $request->{selection} && $_->{trigger} eq $request->{trigger} } @$entries;
        composer_error(69,'The selected workflow trigger changed. Choose the destination again.')
            unless $entry && $entry->{revision} eq $request->{revision};
        my $text = $request->{text};
        my ($title) = ($text =~ /^\s*(\S[^\r\n]*)/);
        $title =~ s/\s+$//;
        my %fields = (text=>$text,title=>substr($title,0,100));
        my %bound = map { $_=>1 } values %{$entry->{inputs}};
        if ($bound{'project.delivery_target'} || $bound{'project.interpreter_provider'}) {
            my $delivery = Actualization::configuration();
            if ($delivery && $delivery->{mode}) {
                $fields{'project.delivery_target'} = $delivery->{target};
                $fields{'project.interpreter_provider'} = $delivery->{provider} // $delivery->{providers}{planning};
            }
        }
        if (my $ref = $request->{spec}) {
            composer_error(68,'This workflow does not accept a specification attachment.') unless @{$entry->{attachments}};
            my ($id,$revision) = ($ref =~ /\Atelos:spec:([^:]+):([1-9][0-9]*)\z/);
            my ($spec) = TelosInterview::rows('telos','spec','show','--id',$id,'--revision',$revision);
            @fields{qw(title spec.ref spec.id spec.revision spec.body)} = ($spec->{title},$ref,@$spec{qw(id revision body)});
            $fields{'spec.obligations'} = JSON::PP->new->canonical->encode(TelosObligations::definitions($id,$revision))
                if $bound{'spec.obligations'};
        }
        my %refs = map { $_=>$fields{$entry->{inputs}{$_}} } grep { exists $fields{$entry->{inputs}{$_}} } keys %{$entry->{inputs}};
        my %definitions;
        my $policy = configured_policy($entry->{artifact},$validate,\%definitions);
        my $instance = quote('composer-' . sha256_hex($json->encode($request->{operation_id})));
        my $values = join(',', $project, $operation, $instance, quote($policy->{definition}),
            payload($request), payload(\%refs), payload(\%definitions));
        StateDB::transaction($db,"INSERT INTO workflow_composer_starts(project,operation,instance,definition,request,inputs,definitions)
            VALUES($values) ON CONFLICT(project,operation) DO NOTHING;
            INSERT INTO instance_policy SELECT $project,$instance," . payload($policy) . " WHERE changes()=1;");
        $record = composer_record($where);
    }
    composer_error(69,'This submission ID has already been used with a different destination or draft.')
        unless JSON::PP->new->canonical->encode($request) eq $record->{request};
    return {id=>$record->{instance},node=>"workflow:$record->{instance}",operation_id=>$request->{operation_id},
        selection=>$request->{selection},trigger=>$request->{trigger},state=>$record->{state}};
}

sub reconcile_composer {
    my $project = project();
    my ($record) = @{StateDB::query($db,"SELECT * FROM workflow_composer_starts WHERE project=$project
        AND state IN ('queued','blocked') AND (retry_at IS NULL OR retry_at<=unixepoch())
        ORDER BY state='blocked',definitions IS NULL,rowid LIMIT 1;",1)};
    return unless $record;
    my ($instance,$operation) = @$record{qw(instance operation)};
    my $where = "project=$project AND operation=" . quote($operation);
    my $ok = eval {
        # Old submissions installed their definitions before recording the intent.
        if (defined $record->{definitions}) {
            my $definitions = JSON::PP->new->decode($record->{definitions});
            install_definition($_,$definitions->{$_}) for sort keys %$definitions;
        }
        my $file = TelosInterview::refs_file(JSON::PP->new->decode($record->{inputs}));
        TelosInterview::rows('workflow','instance','start','--definition',$record->{definition},'--revision',1,
            '--id',$instance,'--refs-file',$file->filename);
        1;
    };
    unless ($ok) {
        my $error = $@;
        chomp $error;
        my $unchanged = defined($record->{error}) && $record->{error} eq $error;
        my $delay = $unchanged ? 60 : 5;
        StateDB::transaction($db,"UPDATE workflow_composer_starts SET state='blocked',error="
            . quote($error) . ",retry_at=unixepoch()+$delay WHERE $where;");
        return if $unchanged;
        return {event=>'composer_start_blocked',instance=>$instance,operation_id=>$operation,detail=>$error};
    }
    StateDB::transaction($db,"UPDATE workflow_composer_starts SET state='started',error=NULL,retry_at=NULL WHERE $where;");
    return {event=>'composer_started',instance=>$instance,operation_id=>$operation};
}

sub runtime_configuration {
    my $registry = configuration();
    require Actualization;
    unless (delivery_selection($registry)) {
        if (my $artifact = Actualization::compatibility_workflow()) {
            $registry->{workflows}{'builtin:delivery'} = $artifact;
        }
    }
    return $registry;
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
            my $policy = configured_policy($artifact,$validate);
            my $body = {definition=>$policy->{definition},policy=>$policy,subscription=>$sub,selection=>$selection,
                compatibility=>$artifact->{compatibility}};
            push @changes, [$selection,$sub->{id},$digest,$body,$previous,$artifact->{compatibility}];
        }
    }
    return unless @changes || keys %live;
    my $frontier = TelosObligations::publication_frontier();
    my $sql = '';
    for my $change (@changes) {
        my ($selection,$subscription,$digest,$body,$previous,$compatibility) = @$change;
        $sql .= "UPDATE workflow_subscriptions SET through_sequence=$frontier WHERE id=$previous->{id};" if $previous;
        my $values = join(',',map { quote($_) } ($selection,$subscription,$digest));
        my $cursor = $frontier;
        if ($compatibility && !$previous) {
            my ($history) = @{StateDB::query($db,"SELECT max(through_sequence) AS last
                FROM workflow_subscriptions WHERE project=$project AND selection=" . quote($selection) .
                ' AND subscription=' . quote($subscription) . ';',1)};
            $cursor = $history->{last} // 0;
        }
        $sql .= "INSERT INTO workflow_subscriptions(project,selection,subscription,digest,body,cursor)
                 VALUES($project,$values," . payload($body) . ",$cursor);";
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
        }
        $sql .= "INSERT INTO workflow_subscription_receipts(subscription,sequence,instance,state,detail)
                 VALUES($id,$sequence," . quote($instance) . ',' . quote($missing ? 'ignored' : 'pending')
              . ',' . ($missing ? 'NULL' : payload($body)) . ");
                 UPDATE workflow_subscriptions SET cursor=$sequence WHERE id=$id;";
        StateDB::transaction($db,$sql);
    }
    my $pending = StateDB::query($db,"SELECT r.* FROM workflow_subscription_receipts r
        JOIN workflow_subscriptions s ON s.id=r.subscription WHERE s.project=$project
        AND (r.state='pending' OR (r.state='blocked' AND r.retry_at<=unixepoch()))
        ORDER BY r.state='blocked',r.sequence,r.subscription;",1);
    for my $receipt (@$pending) {
        my $result = dispatch($receipt);
        return $result if $result;
    }
    return;
}

sub dispatch {
    my ($pending) = @_;
    my $body = JSON::PP->new->decode($pending->{detail});
    my $where = "subscription=$pending->{subscription} AND sequence=$pending->{sequence}";
    my $instance = $pending->{instance};
    my $prepare = $body->{subscription}{prepare};
    my $operation = $prepare && $preparers{$prepare->{operation}};
    my $ok = eval {
        unless ($body->{prepared}) {
            if ($prepare) {
                die "Unknown pinned subscription preparation operation\n" unless $operation;
                my $start = $operation->{prepare}->($body);
                return unless $start;
                if ($start->{existing} || $start->{skip}) {
                    my $state = $start->{existing} ? 'started' : 'ignored';
                    StateDB::transaction($db,"UPDATE workflow_subscription_receipts SET state='$state',instance="
                        . quote($start->{existing}) . ",detail=NULL,error=NULL,retry_at=NULL WHERE $where;");
                    return $start->{receipt};
                }
                $body->{refs} = $start->{refs};
            }
            $body->{prepared} = 1;
            StateDB::transaction($db,"UPDATE workflow_subscription_receipts SET detail=" . payload($body) . " WHERE $where;
                INSERT INTO instance_policy VALUES(" . project() . ',' . quote($instance) . ','
                . payload($body->{policy}) . ");");
        }
        my $file = TelosInterview::refs_file($body->{refs});
        TelosInterview::rows('workflow','instance','start','--definition',$body->{definition},'--revision',1,
            '--id',$instance,'--refs-file',$file->filename);
        1;
    };
    if (!$ok) {
        my $error = quote($@);
        StateDB::transaction($db,"UPDATE workflow_subscription_receipts
            SET state='blocked',error=$error,retry_at=unixepoch()+5 WHERE $where;");
        return {event=>'subscription_blocked',instance=>$pending->{instance}};
    }
    StateDB::transaction($db,"UPDATE workflow_subscription_receipts
        SET state='started',detail=NULL,error=NULL,retry_at=NULL WHERE $where;");
    return {event=>$operation ? $operation->{started} : 'subscription_started',instance=>$instance};
}

sub receipts {
    my $project = project();
    return () unless -f $db && @{StateDB::query($db,"SELECT name FROM sqlite_master WHERE name='workflow_subscription_receipts';",1)};
    return @{StateDB::query($db,"SELECT s.selection,s.subscription,r.sequence,r.instance,r.state,r.error
        FROM workflow_subscription_receipts r JOIN workflow_subscriptions s ON s.id=r.subscription
        WHERE s.project=$project ORDER BY r.sequence,s.selection,s.subscription;",1)};
}

1;
