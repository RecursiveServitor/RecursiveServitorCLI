#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Runs;
use ProjectScope;
use StateDB;
use Encode qw(decode encode encode_utf8 FB_CROAK LEAVE_SRC);
use Getopt::Long qw(GetOptionsFromArray :config no_auto_abbrev no_ignore_case);
use JSON::PP;

my $help = <<'HELP';
Usage: servitor workflow COMMAND [options]
  check SELECTION [--probe STAGE [--refs-file PATH]]
  definition publish --id ID --expected REV --file PATH
  definition list
  definition show --id ID [--revision REV]
  instance start --id ID --definition ID --revision REV [--ref NAME=VALUE ...]
  instance list [--active] [--id ID]
  instance show --id ID
  transition list --id INSTANCE
  transition reserve --id INSTANCE --expected SEQ --operation-id ID [--name NAME]
  transition reservation --id INSTANCE --expected SEQ
  transition release --id INSTANCE --expected SEQ --operation-id ID
  transition history --id INSTANCE
  transition apply --id INSTANCE --expected SEQ --operation-id ID --name NAME [--ref NAME=VALUE ...]
  retry --id ACTION --expected VISIT --attempt UUID --operation-id UUID
  decision request --id INSTANCE --expected SEQ --file PATH
  decision list [--id INSTANCE] [--open]
  decision show --id REQUEST
  decision respond --id REQUEST --file PATH
  child start --id PARENT --expected SEQ --child CHILD --definition DEF --revision REV --until STATE [--require NAME=VALUE ...] [--ref NAME=VALUE ...]
  child list --id PARENT [--expected SEQ]
  child join --id PARENT --expected SEQ --child CHILD [--child CHILD ...] --operation-id OP --name EDGE [--ref NAME=VALUE ...]
  handoff register --id INSTANCE --sequence SEQ --name NAME --ref REF --provider NAME
      [--tag TAG ...] [--after ITEM_ID ...]
  handoff list [--id INSTANCE] [--sequence SEQ] [--unlinked]
  handoff show --key KEY
  handoff attach --key KEY --queue-id ID

instance start and transition apply also accept --refs-file PATH containing a JSON object of string refs.
Definition files are JSON (use - for stdin). The first revision uses --expected 0.
Output is one JSON object per line. A busy database exits with status 75.
HELP

my %options = (
    'definition publish' => [qw(id=s expected=s file=s)],
    'definition list' => [],
    'definition show' => [qw(id=s revision=s)],
    'instance start' => [qw(id=s definition=s revision=s ref=s@ refs-file=s)],
    'instance list' => [qw(active id=s)],
    'instance show' => [qw(id=s)],
    'transition list' => [qw(id=s)],
    'transition history' => [qw(id=s)],
    'transition reserve' => [qw(id=s expected=s operation-id=s name=s)],
    'transition reservation' => [qw(id=s expected=s)],
    'transition release' => [qw(id=s expected=s operation-id=s)],
    'transition apply' => [qw(id=s expected=s operation-id=s name=s ref=s@ refs-file=s)],
    'decision request' => [qw(id=s expected=s file=s recovery=s)],
    'decision list' => [qw(id=s open)],
    'decision show' => [qw(id=s)],
    'decision respond' => [qw(id=s file=s)],
    'child start' => [qw(id=s expected=s child=s definition=s revision=s until=s require=s@ ref=s@)],
    'child join' => [qw(id=s expected=s child=s@ operation-id=s name=s ref=s@)],
    'child list' => [qw(id=s expected=s)],
    'handoff register' => [qw(id=s sequence=s name=s ref=s provider=s tag=s@ after=s@)],
    'handoff list' => [qw(id=s sequence=s unlinked)],
    'handoff show' => [qw(key=s)],
    'handoff attach' => [qw(key=s queue-id=s)],
);
if (@ARGV && ($ARGV[0] =~ /\A(?:-h|--help)\z/ || $ARGV[-1] eq '--help')) {
    print $help;
    exit;
}
if (@ARGV && $ARGV[0] eq 'check') {
    exec "$FindBin::Bin/servitor",'workflow',@ARGV or die "Workflow check: $!\n";
}
if (@ARGV && $ARGV[0] eq 'retry') {
    shift @ARGV;
    exec "$FindBin::Bin/servitor",'action','retry',@ARGV or die "Workflow retry: $!\n";
}
my $command = join(' ', splice(@ARGV, 0, 2));
my %opt;
die $help unless exists $options{$command}
    && GetOptionsFromArray(\@ARGV, \%opt, @{$options{$command}}) && !@ARGV;

sub utf8 { return decode('UTF-8', $_[0], FB_CROAK | LEAVE_SRC); }
sub qsql { return Runs::quote_sql(encode('UTF-8', $_[0], FB_CROAK | LEAVE_SRC)); }
sub required {
    my ($key) = @_;
    die "Missing --$key\n" unless defined $opt{$key} && length $opt{$key};
    return $opt{$key};
}
sub value { return qsql(utf8(required($_[0]))); }
sub number {
    my ($key, $min) = @_;
    my $n = required($key);
    die "Invalid --$key\n" unless $n =~ /\A[0-9]{1,18}\z/ && $n >= $min;
    return 0 + $n;
}
sub name {
    my ($value) = @_;
    die "Expected a name using letters, digits, underscores or hyphens\n"
        unless defined $value && !ref($value) && $value =~ /\A[a-zA-Z0-9_][a-zA-Z0-9_-]*\z/;
    return $value;
}
sub names {
    my ($values) = @_;
    die "Expected a list of names\n" unless ref($values) eq 'ARRAY';
    my %seen;
    for my $value (@$values) {
        name($value);
        die "Duplicate name $value\n" if $seen{$value}++;
    }
    return @$values;
}
sub fields {
    my ($obj, @allowed) = @_;
    die "Expected a JSON object\n" unless ref($obj) eq 'HASH';
    my %allowed = map { $_ => 1 } @allowed;
    for my $key (keys %$obj) {
        die "Unknown definition field $key\n" unless $allowed{$key};
    }
}

umask 0077;
my $project = Runs::quote_sql(ProjectScope::key());
my $db = "$Runs::dir/workflow.sqlite3";
my $json = JSON::PP->new->canonical;

sub definition_rows {
    my ($where) = @_;
    return "SELECT d.id,d.revision,d.initial,d.published_at,
        (SELECT json_group_array(name) FROM (SELECT name FROM states
            WHERE project=d.project AND definition=d.id AND revision=d.revision ORDER BY name)) AS states,
        (SELECT json_group_array(name) FROM (SELECT name FROM states
            WHERE project=d.project AND definition=d.id AND revision=d.revision AND terminal=1 ORDER BY name)) AS terminal,
        (SELECT json_group_array(json_object('name',e.name,'from',e.source,'to',e.destination,
            'requires',json((SELECT json_group_array(name) FROM (SELECT name FROM required_refs
                WHERE project=e.project AND definition=e.definition AND revision=e.revision
                    AND source=e.source AND edge=e.name ORDER BY name)))))
         FROM (SELECT * FROM edges WHERE project=d.project AND definition=d.id AND revision=d.revision
               ORDER BY source,name) e) AS transitions
        FROM definitions d WHERE d.project=$project AND $where ORDER BY d.id,d.revision;";
}

sub latest_definition {
    return 'd.revision=(SELECT max(revision) FROM definitions WHERE project=d.project AND id=d.id)';
}

sub publish_definition {
    my $id = value('id');
    my $expected = number('expected', 0);
    my $revision = $expected + 1;
    my $path = required('file');
    my $fh = \*STDIN;
    if ($path ne '-') {
        open $fh, '<:raw', $path or die "$path: $!\n";
    }
    local $/;
    my $body = decode_json(<$fh> // '');
    fields($body, qw(initial states terminal transitions));
    my $initial = name($body->{initial});
    my @states = names($body->{states});
    my %states = map { $_ => 1 } @states;
    my %terminal = map { $_ => 1 } names($body->{terminal} // []);
    die "Initial and terminal states must be declared\n"
        if !$states{$initial} || grep { !$states{$_} } keys %terminal;
    die "Expected a list of transitions\n" unless ref($body->{transitions}) eq 'ARRAY';

    my $scope = "$project,$id,$revision";
    my $sql = StateDB::guard('definition_revision_conflict',
        "coalesce((SELECT max(revision) FROM definitions WHERE project=$project AND id=$id),0)=$expected");
    $sql .= "INSERT INTO definitions VALUES($scope," . qsql($initial) . ",unixepoch());";
    for my $state (@states) {
        $sql .= "INSERT INTO states VALUES($scope," . qsql($state) . "," . ($terminal{$state} // 0) . ");";
    }
    my %edges;
    for my $edge (@{$body->{transitions}}) {
        fields($edge, qw(name from to requires));
        my ($from, $to, $edge_name) = map { name($edge->{$_}) } qw(from to name);
        die "Transition $edge_name uses an undeclared state\n" unless $states{$from} && $states{$to};
        die "Terminal state $from has an outgoing transition\n" if $terminal{$from};
        die "Duplicate transition $edge_name from $from\n" if $edges{$from}{$edge_name}++;
        my $edge_scope = join(',', $scope, qsql($from), qsql($edge_name));
        $sql .= "INSERT INTO edges VALUES($edge_scope," . qsql($to) . ");";
        for my $ref (names($edge->{requires} // [])) {
            $sql .= "INSERT INTO required_refs VALUES($edge_scope," . qsql($ref) . ");";
        }
    }
    return $sql . definition_rows("d.id=$id AND d.revision=$revision");
}

sub request_refs {
    my ($option,$table) = @_;
    $option //= 'ref';
    $table //= 'request_refs';
    my $sql = "CREATE TEMP TABLE $table(name TEXT PRIMARY KEY, ref TEXT NOT NULL);";
    my %seen;
    my @pairs = map { [split /=/, utf8($_), 2] } @{$opt{$option} // []};
    if (defined $opt{'refs-file'} && $option eq 'ref') {
        open my $fh, '<:raw', required('refs-file') or die "Open refs: $!";
        local $/;
        my $refs = decode_json(<$fh>);
        die "Expected a refs object\n" unless ref($refs) eq 'HASH';
        push @pairs, map { [$_,$refs->{$_}] } keys %$refs;
    }
    for my $pair (@pairs) {
        my ($key, $ref) = @$pair;
        die "Invalid reference value\n" if ref($ref) || (defined($ref) && index($ref,"\0") >= 0);
        name($key);
        die "Missing value for reference $key\n" unless defined $ref && length $ref;
        die "Duplicate reference $key\n" if $seen{$key}++;
        $sql .= "INSERT INTO $table VALUES(" . qsql($key) . "," . qsql($ref) . ");";
    }
    return $sql;
}

sub same_refs {
    my ($stored) = @_;
    my $request = 'SELECT name,ref FROM request_refs';
    return "NOT EXISTS ($stored EXCEPT $request) AND NOT EXISTS ($request EXCEPT $stored)";
}

sub instance_rows {
    my ($where, $start_receipt) = @_;
    my $state = $start_receipt ? 'd.initial' : 'i.state';
    my $sequence = $start_receipt ? '0' : 'i.sequence';
    return "SELECT i.id,i.definition,i.revision,$state AS state,$sequence AS sequence,i.started_at,s.terminal,
            (SELECT json_group_object(name,ref) FROM instance_refs
                WHERE project=i.project AND instance=i.id) AS refs
        FROM instances i JOIN definitions d
            ON d.project=i.project AND d.id=i.definition AND d.revision=i.revision
        JOIN states s ON s.project=i.project AND s.definition=i.definition AND s.revision=i.revision AND s.name=$state
        WHERE i.project=$project AND $where ORDER BY i.started_at,i.id;";
}

sub start_instance {
    my ($child_mode) = @_;
    my ($id, $def, $rev) = (value('id'), value('definition'), number('revision', 1));
    my $instance = "project=$project AND id=$id";
    my $refs = "SELECT name,ref FROM instance_refs WHERE project=$project AND instance=$id";
    return request_refs()
        . "CREATE TEMP TABLE new_instance AS SELECT * FROM definitions
            WHERE project=$project AND id=$def AND revision=$rev
                  AND NOT EXISTS (SELECT 1 FROM instances WHERE $instance);
           INSERT INTO instances(project,id,definition,revision,state,started_at)
           SELECT project,$id,id,revision,initial,unixepoch() FROM new_instance;
           INSERT INTO instance_refs SELECT n.project,$id,r.name,r.ref FROM new_instance n CROSS JOIN request_refs r;"
        . StateDB::guard('instance_start_conflict', "EXISTS (SELECT 1 FROM instances WHERE $instance
            AND definition=$def AND revision=$rev) AND " . same_refs($refs))
        . ($child_mode ? "" : instance_rows("i.id=$id", 1));
}

sub transition_rows {
    my ($where) = @_;
    return "SELECT t.instance,t.sequence-1 AS expected,t.sequence,t.operation_id,t.name,t.source,t.destination,t.applied_at,
            (SELECT json_group_object(name,ref) FROM transition_refs
                WHERE project=t.project AND instance=t.instance AND sequence=t.sequence) AS refs
            FROM transitions t WHERE t.project=$project AND $where ORDER BY t.sequence;";
}

sub available_transitions {
    my $id = value('id');
    return "SELECT i.sequence,e.name,e.source,e.destination,
            (SELECT json_group_array(name) FROM (SELECT name FROM required_refs
                WHERE project=e.project AND definition=e.definition AND revision=e.revision
                    AND source=e.source AND edge=e.name ORDER BY name)) AS requires
        FROM instances i JOIN edges e ON e.project=i.project AND e.definition=i.definition
            AND e.revision=i.revision AND e.source=i.state WHERE i.project=$project AND i.id=$id ORDER BY e.name;";
}

sub visit_reservation {
    my ($id,$seq,$op) = (value('id'),number('expected',0),value('operation-id'));
    my $visit = "project=$project AND instance=$id AND sequence=$seq";
    my $edge = defined($opt{name}) ? value('name') : 'NULL';
    return StateDB::guard('stale_visit', "EXISTS (SELECT 1 FROM instances WHERE project=$project AND id=$id AND sequence=$seq)")
        . ($command eq 'transition reserve'
            ? StateDB::guard('invalid_reservation', "NOT EXISTS (SELECT 1 FROM transitions WHERE project=$project AND instance=$id AND operation_id=$op)
                AND EXISTS (SELECT 1 FROM instances i JOIN states s ON s.project=i.project AND s.definition=i.definition
                  AND s.revision=i.revision AND s.name=i.state WHERE i.project=$project AND i.id=$id AND s.terminal=0
                  AND ($edge IS NULL OR EXISTS (SELECT 1 FROM edges e WHERE e.project=i.project AND e.definition=i.definition
                    AND e.revision=i.revision AND e.source=i.state AND e.name=$edge)))")
                . "INSERT INTO visit_reservations VALUES($project,$id,$seq,$op,$edge) ON CONFLICT DO NOTHING;"
                . StateDB::guard('visit_reserved',"EXISTS (SELECT 1 FROM visit_reservations WHERE $visit AND operation_id=$op AND name IS $edge)")
            : StateDB::guard('visit_reserved',"NOT EXISTS (SELECT 1 FROM visit_reservations WHERE $visit AND operation_id!=$op)")
                . "DELETE FROM visit_reservations WHERE $visit AND operation_id=$op;")
        . "SELECT $seq AS sequence;";
}

sub apply_transition {
    my ($join_inputs,$decision) = @_;
    my ($id, $op, $edge, $expected) = (value('id'), value('operation-id'), value('name'), number('expected', 0));
    my $instance = "project=$project AND id=$id";
    my $lookup = "SELECT sequence FROM transitions WHERE project=$project AND instance=$id AND operation_id=$op";
    my $stored = "SELECT name,ref FROM transition_refs WHERE project=$project AND instance=$id AND sequence=($lookup)";
    my $decided = defined($decision) ? " AND d.id!=$decision" : '';
    return request_refs() . ($join_inputs // '')
        . StateDB::guard('transition_replay_conflict', "NOT EXISTS ($lookup) OR
            (EXISTS (SELECT 1 FROM transitions WHERE project=$project AND instance=$id AND operation_id=$op
               AND sequence=$expected+1 AND name=$edge) AND " . same_refs($stored) . ")")
        . "CREATE TEMP TABLE new_transition AS
           SELECT i.project,i.id AS instance,i.sequence+1 AS sequence,$op AS operation_id,e.name,e.source,e.destination
           FROM instances i JOIN edges e ON e.project=i.project AND e.definition=i.definition
               AND e.revision=i.revision AND e.source=i.state AND e.name=$edge
           WHERE i.project=$project AND i.id=$id AND i.sequence=$expected AND NOT EXISTS ($lookup)
             AND NOT EXISTS (SELECT 1 FROM operator_decisions d, json_each(d.request,'\$.choices') c
               WHERE d.project=i.project AND d.instance=i.id AND d.visit=$expected
               AND json_extract(c.value,'\$.edge')=$edge $decided)
             AND NOT EXISTS (SELECT 1 FROM visit_reservations WHERE project=$project AND instance=$id AND sequence=$expected AND (operation_id!=$op OR name IS NOT $edge))
             AND NOT EXISTS (
                 SELECT 1 FROM required_refs r WHERE r.project=e.project AND r.definition=e.definition
                     AND r.revision=e.revision AND r.source=e.source AND r.edge=e.name
                     AND NOT EXISTS (SELECT 1 FROM request_refs WHERE name=r.name));"
        . StateDB::guard('transition_state_or_reference_conflict', "EXISTS ($lookup) OR EXISTS (SELECT 1 FROM new_transition)")
        . "INSERT INTO transitions SELECT *,unixepoch() FROM new_transition;
           DELETE FROM visit_reservations WHERE project=$project AND instance=$id AND sequence=$expected AND operation_id=$op;
           INSERT INTO transition_refs SELECT n.project,n.instance,n.sequence,r.name,r.ref
               FROM new_transition n CROSS JOIN request_refs r;
           UPDATE instances SET state=(SELECT destination FROM new_transition),sequence=sequence+1
               WHERE $instance AND EXISTS (SELECT 1 FROM new_transition);"
        . (defined $decision ? '' : transition_rows("t.instance=$id AND t.operation_id=$op"));
}

sub decision_file {
    my $path = required('file');
    my $fh = \*STDIN;
    open $fh,'<:raw',$path or die "$path: $!\n" if $path ne '-';
    local $/;
    return decode_json(<$fh> // '');
}

sub decision_rows {
    my ($where) = @_;
    return "SELECT d.id,d.instance,d.visit,d.request,d.response,d.operation_id,d.kind,
        CASE WHEN d.operation_id IS NOT NULL AND d.kind='transition' THEN d.visit+1 ELSE i.sequence END AS sequence,
        CASE WHEN d.operation_id IS NOT NULL THEN 'resolved' WHEN d.visit=i.sequence THEN 'open'
        ELSE 'closed' END AS status
        FROM (SELECT *, 'transition' AS kind FROM operator_decisions
              UNION ALL SELECT *, 'recovery' AS kind FROM workflow_recovery_decisions) d
        JOIN instances i ON i.project=d.project AND i.id=d.instance
        WHERE d.project=$project AND ($where) ORDER BY i.started_at,d.instance,d.visit;";
}

sub decision_text {
    return defined($_[0]) && !ref($_[0]) && $_[0] =~ /\S/ && index($_[0],"\0")<0;
}
sub invalid_decision_response {
    my ($reason) = @_;
    if ($ENV{SERVITOR_API_ERRORS}) {
        print STDERR "$reason\n";
        exit 68;
    }
    die "$reason\n";
}

sub recovery_decision_request {
    my ($request) = @_;
    my ($instance,$visit) = (value('id'),number('expected',0));
    my $token = required('recovery');
    die "Invalid recovery decision identity\n" unless $token =~ /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/;
    fields($request,qw(prompt subject preview));
    for my $field (qw(prompt subject preview)) {
        die "Invalid recovery decision $field\n" unless decision_text($request->{$field});
    }
    $request->{choices} = [{id=>'evidence',label=>'Provide evidence',text=>'required'}];
    $request->{text_label} = 'What did you observe?';
    my $id = qsql("recovery:$token");
    my $body = qsql($json->encode($request));
    my $where = "project=$project AND id=$id";
    return "INSERT INTO workflow_recovery_decisions(project,id,instance,visit,request)
          SELECT project,$id,id,sequence,$body FROM instances WHERE project=$project AND id=$instance AND sequence=$visit
          ON CONFLICT DO NOTHING;"
        . StateDB::guard('recovery_decision_conflict',"EXISTS (
            SELECT 1 FROM workflow_recovery_decisions WHERE $where
                AND instance=$instance AND visit=$visit AND request=$body)")
        . decision_rows("d.id=$id");
}

sub decision_request {
    my $request = decision_file();
    return recovery_decision_request($request) if defined $opt{recovery};
    fields($request,qw(prompt subject preview choices text_label));
    die "Decision requires a prompt and choices\n" unless decision_text($request->{prompt})
        && ref($request->{choices}) eq 'ARRAY' && @{$request->{choices}};
    for my $field (qw(subject preview text_label)) {
        die "Invalid decision $field\n" if exists $request->{$field} && !decision_text($request->{$field});
    }
    my ($id,$visit) = (value('id'),number('expected',0));
    my %choices;
    my $sql = "CREATE TEMP TABLE decision_edges(edge TEXT NOT NULL,text_ref TEXT,subject_ref TEXT);";
    for my $choice (@{$request->{choices}}) {
        fields($choice,qw(id label edge text text_ref bind_subject));
        my ($key,$edge) = map { name($_) } @$choice{qw(id edge)};
        die "Duplicate decision choice $key\n" if $choices{$key}++;
        die "Decision choice requires a label\n" unless decision_text($choice->{label});
        $choice->{text} //= 'none';
        die "Invalid decision choice text mode\n" unless $choice->{text} =~ /\A(?:none|optional|required)\z/;
        my $text_ref = $choice->{text} eq 'none' ? undef : name($choice->{text_ref});
        my $ref = $choice->{text} eq 'required' ? qsql($text_ref) : 'NULL';
        my $subject_ref = 'NULL';
        if (exists $choice->{bind_subject}) {
            die "Decision choice cannot bind a missing subject\n" unless defined $request->{subject};
            my $subject = name($choice->{bind_subject});
            die "Decision subject and text need different refs\n" if defined($text_ref) && $subject eq $text_ref;
            $subject_ref = qsql($subject);
        }
        $sql .= "INSERT INTO decision_edges VALUES(" . qsql($edge) . ",$ref,$subject_ref);";
    }
    my $body = qsql($json->encode($request));
    my $stored = "d.instance=$id AND d.visit=$visit";
    my $same = "EXISTS (SELECT 1 FROM operator_decisions d WHERE d.project=$project AND $stored AND d.request=$body)";
    my $eligible = "EXISTS (SELECT 1 FROM instances i WHERE i.id=$id AND i.project=$project
        AND i.sequence=$visit AND NOT EXISTS (SELECT 1 FROM decision_edges c WHERE NOT EXISTS (
          SELECT 1 FROM edges e WHERE e.project=i.project AND e.definition=i.definition
          AND e.revision=i.revision AND e.source=i.state AND e.name=c.edge AND NOT EXISTS (
            SELECT 1 FROM required_refs r WHERE r.project=e.project AND r.definition=e.definition
            AND r.revision=e.revision AND r.source=e.source AND r.edge=e.name
            AND r.name IS NOT c.text_ref AND r.name IS NOT c.subject_ref))))";
    return $sql . StateDB::guard('decision_request_conflict',
        "$same OR ($eligible AND NOT EXISTS (SELECT 1 FROM operator_decisions d WHERE d.project=$project AND $stored))")
        . "INSERT INTO operator_decisions(project,id,instance,visit,request)
             SELECT $project,'decision:' || $id || ':' || $visit,$id,$visit,$body WHERE NOT ($same);"
        . decision_rows($stored);
}

sub decision_respond {
    my $id = value('id');
    my ($row) = @{StateDB::query($db,decision_rows("d.id=$id"),1)};
    unless ($row) {
        exit 44 if $ENV{SERVITOR_API_ERRORS};
        die "Unknown decision request\n";
    }
    my $input = decision_file();
    fields($input,qw(expected subject choice text operation_id));
    my $request = $json->decode($row->{request});
    my ($choice) = grep { $_->{id} eq ($input->{choice}//'') } @{$request->{choices}};
    invalid_decision_response('Invalid decision choice or operation ID') unless $choice && decision_text($input->{operation_id});
    if (!defined($input->{expected}) || ref($input->{expected}) || $input->{expected} !~ /\A[0-9]+\z/
        || $input->{expected} != $row->{visit} || ($input->{subject}//'') ne ($request->{subject}//'')) {
        exit 49 if $ENV{SERVITOR_API_ERRORS};
        die "Decision visit or subject changed\n";
    }
    invalid_decision_response('Invalid decision response text') if (defined($input->{text}) && !decision_text($input->{text}))
        || ($choice->{text} eq 'none' && defined($input->{text}))
        || ($choice->{text} eq 'required' && !defined($input->{text}));
    my $op = qsql($input->{operation_id});
    my $body = qsql($json->encode({%$input,actor=>'operator'}));
    my $where = "project=$project AND id=$id";
    if ($row->{kind} eq 'recovery') {
        my $table = 'workflow_recovery_decisions';
        return StateDB::guard('recovery_response_conflict', "EXISTS (
            SELECT 1 FROM $table d JOIN instances i ON i.project=d.project AND i.id=d.instance
            WHERE d.project=$project AND d.id=$id AND
                ((d.operation_id IS NULL AND i.sequence=d.visit) OR (d.operation_id=$op AND d.response=$body)))")
            . "UPDATE $table SET operation_id=$op,response=$body WHERE $where AND operation_id IS NULL;"
            . decision_rows("d.id=$id");
    }
    my $existing = "SELECT 1 FROM operator_decisions WHERE $where AND operation_id IS NOT NULL";
    my $same = "EXISTS (SELECT 1 FROM operator_decisions WHERE $where AND operation_id=$op AND response=$body)";
    my %args = (id=>encode_utf8($row->{instance}),expected=>$row->{visit},
        'operation-id'=>encode_utf8($input->{operation_id}),name=>$choice->{edge});
    push @{$args{ref}},encode_utf8("$choice->{text_ref}=$input->{text}") if defined $input->{text};
    push @{$args{ref}},encode_utf8("$choice->{bind_subject}=$request->{subject}") if defined $choice->{bind_subject};
    %opt = %args;
    return StateDB::guard('decision_response_conflict', "NOT EXISTS ($existing) OR $same")
        . apply_transition(undef,$id)
        . "UPDATE operator_decisions SET operation_id=$op,response=$body WHERE $where AND operation_id IS NULL;"
        . decision_rows("d.id=$id");
}

sub children_query {
    my ($parent,$visit) = @_;
    my $filter = defined $visit ? " AND c.visit=$visit" : '';
    my $conditions = "SELECT name,ref FROM child_conditions WHERE project=c.project AND child=c.child";
    my $results = "SELECT name,ref FROM transition_refs WHERE project=c.project AND instance=c.child AND sequence=i.sequence";
    my $met = "i.state=c.until_state AND NOT EXISTS ($conditions EXCEPT $results)";
    return "SELECT c.parent,c.visit,c.child,c.until_state,i.state,i.sequence,s.terminal,($met) AS satisfied,
        (SELECT json_group_object(name,ref) FROM ($conditions)) AS conditions,
        j.operation_id AS join_operation,
        CASE WHEN j.operation_id IS NOT NULL THEN 'joined' WHEN p.sequence<>c.visit THEN 'closed_visit' WHEN $met THEN 'satisfied'
             WHEN s.terminal THEN 'failed' ELSE 'waiting' END AS disposition,
        (SELECT json_group_object(name,ref) FROM transition_refs WHERE project=c.project
            AND instance=c.child AND sequence=i.sequence) AS refs
        FROM child_requests c LEFT JOIN child_joins j ON j.project=c.project AND j.parent=c.parent AND j.visit=c.visit
        JOIN instances i ON i.project=c.project AND i.id=c.child
        JOIN instances p ON p.project=c.project AND p.id=c.parent
        JOIN states s ON s.project=i.project AND s.definition=i.definition AND s.revision=i.revision AND s.name=i.state
        WHERE c.project=$project AND c.parent=$parent $filter";
}

sub start_child {
    my ($parent,$visit,$child,$until,$def,$rev) =
        (value('id'),number('expected',0),value('child'),value('until'),value('definition'),number('revision',1));
    my $existing = "EXISTS (SELECT 1 FROM child_requests WHERE project=$project AND parent=$parent
        AND visit=$visit AND child=$child AND until_state=$until)";
    my $sql = StateDB::guard('child_request_conflict', "$existing OR
        (NOT EXISTS (SELECT 1 FROM instances WHERE project=$project AND id=$child)
        AND EXISTS (SELECT 1 FROM instances p JOIN states s ON s.project=p.project
            AND s.definition=p.definition AND s.revision=p.revision AND s.name=p.state
            WHERE p.project=$project AND p.id=$parent AND p.sequence=$visit AND s.terminal=0)
        AND EXISTS (SELECT 1 FROM states WHERE project=$project AND definition=$def
            AND revision=$rev AND name=$until AND terminal=1))");
    my $stored = "SELECT name,ref FROM child_conditions WHERE project=$project AND child=$child";
    my $requested = 'SELECT name,ref FROM requested_conditions';
    $sql .= request_refs('require','requested_conditions')
        . StateDB::guard('child_condition_conflict',"NOT $existing OR
            (NOT EXISTS ($stored EXCEPT $requested) AND NOT EXISTS ($requested EXCEPT $stored))");
    local $opt{id} = $opt{child};
    return $sql . start_instance(1)
        . "INSERT INTO child_requests SELECT $project,$parent,$visit,$child,$until WHERE NOT $existing;
            INSERT OR IGNORE INTO child_conditions SELECT $project,$child,name,ref FROM requested_conditions;"
        . children_query($parent,$visit) . " AND c.child=$child;";
}

sub join_children {
    my ($parent,$visit) = (value('id'),number('expected',0));
    my @children = @{$opt{child} // []};
    die "Supply at least one --child\n" unless @children;
    my $sql = 'CREATE TEMP TABLE joining(id TEXT PRIMARY KEY);';
    $sql .= "INSERT INTO joining VALUES(" . qsql(utf8($_)) . ");" for @children;
    my $query = children_query($parent,$visit);
    $sql .= StateDB::guard('children_unsatisfied', "NOT EXISTS (SELECT id FROM joining EXCEPT
        SELECT child FROM ($query) WHERE satisfied) AND NOT EXISTS
        (SELECT child FROM ($query) EXCEPT SELECT id FROM joining)");
    # Final transitions and terminal instance states are immutable, including on replay.
    $sql .= "INSERT INTO request_refs SELECT 'children',json_group_object(child,
        json_object('state',state,'sequence',sequence,'refs',json(refs))) FROM ($query ORDER BY child);";
    my $op = value('operation-id');
    $sql .= StateDB::guard('join_operation_conflict', "NOT EXISTS (SELECT 1 FROM transitions WHERE
        project=$project AND instance=$parent AND operation_id=$op) OR EXISTS (SELECT 1 FROM child_joins WHERE
        project=$project AND parent=$parent AND visit=$visit AND operation_id=$op)");
    return apply_transition($sql) . "INSERT INTO child_joins VALUES($project,$parent,$visit,$op) ON CONFLICT DO NOTHING;";
}

sub handoff_rows {
    my ($where) = @_;
    my $sql = "SELECT h.instance,h.sequence,h.name,h.submission_key,h.ref,h.provider,h.queue_id,h.created_at,
                      i.sequence AS current_sequence,s.terminal";
    for my $field (['tag','tags'], ['after','prerequisites']) {
        my ($kind, $column) = @$field;
        $sql .= ", (SELECT json_group_array(value) FROM (SELECT value FROM handoff_inputs
                WHERE project=h.project AND submission_key=h.submission_key AND kind='$kind' ORDER BY value)) AS $column";
    }
    return $sql . " FROM handoffs h JOIN instances i ON i.project=h.project AND i.id=h.instance
        JOIN states s ON s.project=i.project AND s.definition=i.definition AND s.revision=i.revision AND s.name=i.state
        WHERE h.project=$project AND $where ORDER BY h.instance,h.sequence,h.name;";
}

sub register_handoff {
    my ($id, $sequence, $dispatch, $ref, $provider) =
        (value('id'), number('sequence', 0), value('name'), value('ref'), value('provider'));
    open my $random, '<', '/proc/sys/kernel/random/uuid' or die "uuid: $!\n";
    chomp(my $uuid = <$random>);
    my $key = qsql("workflow:$uuid");
    my $which = "h.instance=$id AND h.sequence=$sequence AND h.name=$dispatch";
    my $where = "h.project=$project AND $which";
    my $sql = 'CREATE TEMP TABLE request_inputs(kind TEXT, value TEXT, PRIMARY KEY (kind,value));';
    for my $kind (qw(tag after)) {
        for my $input (@{$opt{$kind} // []}) {
            $sql .= "INSERT OR IGNORE INTO request_inputs VALUES('$kind'," . qsql(utf8($input)) . ");";
        }
    }
    my $stored = "SELECT kind,value FROM handoff_inputs WHERE project=$project
        AND submission_key=(SELECT submission_key FROM handoffs h WHERE $where)";
    my $requested = 'SELECT kind,value FROM request_inputs';
    return $sql . "INSERT INTO handoffs(project,instance,sequence,name,submission_key,ref,provider,created_at)
        SELECT i.project,i.id,i.sequence,$dispatch,$key,$ref,$provider,unixepoch()
        FROM instances i JOIN states s ON s.project=i.project AND s.definition=i.definition
            AND s.revision=i.revision AND s.name=i.state
        WHERE i.project=$project AND i.id=$id AND i.sequence=$sequence AND s.terminal=0
            AND NOT EXISTS (SELECT 1 FROM handoffs h WHERE $where);
        INSERT INTO handoff_inputs SELECT h.project,h.submission_key,r.kind,r.value
            FROM handoffs h CROSS JOIN request_inputs r WHERE h.project=$project AND h.submission_key=$key;"
        . StateDB::guard('handoff_registration_conflict', "EXISTS (SELECT 1 FROM handoffs h WHERE $where
            AND ref=$ref AND provider=$provider) AND NOT EXISTS ($stored EXCEPT $requested)
            AND NOT EXISTS ($requested EXCEPT $stored)")
        . handoff_rows($which);
}

sub list_handoffs {
    my @where = ('1');
    push @where, 'h.instance=' . value('id') if defined $opt{id};
    push @where, 'h.sequence=' . number('sequence', 0) if defined $opt{sequence};
    push @where, 'h.queue_id IS NULL' if $opt{unlinked};
    return handoff_rows(join(' AND ', @where));
}

sub attach_handoff {
    my ($key, $id) = (value('key'), value('queue-id'));
    my $stored = StateDB::query($db, handoff_rows("h.submission_key=$key"), 1)->[0]
        or die "No matching workflow handoff\n";
    # Queue lookup precedes the Workflow write transaction. The keyed receipt is immutable.
    open my $queue, '-|', "$FindBin::Bin/queue", 'first', '--key', required('key') or die "queue: $!\n";
    my $line = <$queue>;
    unless (close $queue) {
        exit 75 if $? == (75 << 8);
        die "Queue lookup failed\n";
    }
    my $receipt = defined $line ? decode_json($line) : {};
    die "Queue receipt does not match workflow handoff\n"
        unless defined $receipt->{id} && $receipt->{id} eq utf8(required('queue-id'))
            && $receipt->{ref} eq $stored->{ref} && $receipt->{provider} eq $stored->{provider}
            && $json->encode($receipt->{tags}) eq $json->encode($json->decode($stored->{tags}))
            && $json->encode($receipt->{prerequisites}) eq $json->encode($json->decode($stored->{prerequisites}));
    my $where = "project=$project AND submission_key=$key";
    return StateDB::guard('handoff_receipt_conflict', "EXISTS (SELECT 1 FROM handoffs h WHERE $where
        AND (queue_id IS NULL OR queue_id=$id))")
        . "UPDATE handoffs SET queue_id=$id WHERE $where;"
        . handoff_rows("h.submission_key=$key");
}

my %writes = (
    'definition publish' => \&publish_definition,
    'instance start' => \&start_instance,
    'child start' => \&start_child, 'child join' => \&join_children,
    'transition reserve' => \&visit_reservation, 'transition release' => \&visit_reservation,
    'transition apply' => \&apply_transition,
    'decision request' => \&decision_request, 'decision respond' => \&decision_respond,
    'handoff register' => \&register_handoff,
    'handoff attach' => \&attach_handoff,
);
my %reads = (
    'decision list' => sub {
        my @filters = ('1');
        push @filters, 'd.instance=' . value('id') if defined $opt{id};
        push @filters, 'd.operation_id IS NULL AND d.visit=i.sequence' if $opt{open};
        return decision_rows(join ' AND ',@filters);
    },
    'decision show' => sub { decision_rows('d.id=' . value('id')) },
    'transition reservation' => sub {
        return "SELECT operation_id,name FROM visit_reservations WHERE project=$project AND instance="
            . value('id') . ' AND sequence=' . number('expected',0) . ';';
    },
    'child list' => sub { children_query(value('id'),defined $opt{expected} ? number('expected',0) : undef) . ' ORDER BY c.visit,c.child;' },
    'definition list' => sub { definition_rows(latest_definition()) },
    'definition show' => sub { definition_rows('d.id=' . value('id') . ' AND ' .
        (defined $opt{revision} ? 'd.revision=' . number('revision', 1) : latest_definition())) },
    'instance list' => sub {
        my @filters = ('1');
        push @filters, 's.terminal=0' if $opt{active};
        push @filters, 'i.id=' . value('id') if defined $opt{id};
        instance_rows(join ' AND ', @filters);
    },
    'instance show' => sub { instance_rows('i.id=' . value('id')) },
    'transition list' => \&available_transitions,
    'transition history' => sub { transition_rows('t.instance=' . value('id')) },
    'handoff list' => \&list_handoffs,
    'handoff show' => sub { handoff_rows('h.submission_key=' . value('key')) },
);
StateDB::init($db, "$FindBin::Bin/lib/workflow.sql",7);
my $write = $writes{$command};
my $sql = ($write // $reads{$command})->();
my $rows = $write ? StateDB::transaction($db, $sql) : StateDB::query($db, $sql, 1);
exit 44 if $ENV{SERVITOR_API_ERRORS} && !@$rows && $command =~ / show\z/;
die "No matching Workflow record\n" if !@$rows && $command =~ / show\z/;
for my $row (@$rows) {
    if ($command =~ /\Adecision /) {
        $row->{request} = $json->decode($row->{request});
        $row->{response} = $json->decode($row->{response}) if defined $row->{response};
    }
    for my $field (qw(states terminal transitions refs requires tags prerequisites conditions)) {
        next unless exists $row->{$field};
        next if $field eq 'terminal' && $command !~ /\Adefinition /;
        $row->{$field} = $json->decode($row->{$field});
    }
    print encode_json($row), "\n";
}
