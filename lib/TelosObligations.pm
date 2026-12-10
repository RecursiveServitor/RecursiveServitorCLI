package TelosObligations;
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use Encode qw(encode_utf8);
use File::Basename qw(dirname);
use JSON::PP;
use ProjectScope;
use Runs;
use StateDB;
use TelosInterview ();

our $db = "$Runs::dir/telos.sqlite3";
my $json = JSON::PP->new->canonical->utf8;
sub quote { Runs::quote_sql(utf8::is_utf8($_[0]) ? encode_utf8($_[0]) : $_[0]) }
sub project { quote(ProjectScope::key()) }
sub digest { sha256_hex($json->encode($_[0])) }
sub object_id { defined $_[0] && !ref($_[0]) && $_[0] =~ /\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z/ }
sub token { defined $_[0] && !ref($_[0]) && $_[0] =~ /\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}\z/ }
sub text { defined $_[0] && !ref($_[0]) && length($_[0]) && $_[0] =~ /\S/ && index($_[0],"\0")<0 }
sub head {
    my ($ref) = @_;
    open my $git,'-|','git','rev-parse','--verify','--quiet',"$ref^{commit}" or die "git: $!";
    chomp(my $oid = <$git> // '');
    return close($git) && object_id($oid) ? $oid : undef;
}
sub git_commit {
    my ($ref) = @_;
    return head($ref) // die "Cannot resolve source $ref\n";
}
sub initialize {
    StateDB::init($db,dirname(__FILE__) . '/telos.sql',6);
    my $legacy = "$Runs::dir/telos-obligations.sqlite3";
    return unless -s $legacy;
    my $marker = "name='legacy-obligations'";
    return if @{StateDB::query($db,"SELECT name FROM telos_migrations WHERE $marker;",1)};
    my $pending = "NOT EXISTS (SELECT 1 FROM telos_migrations WHERE $marker)";
    StateDB::transaction($db,"ATTACH DATABASE " . quote($legacy) . " AS legacy;
        INSERT INTO obligations SELECT * FROM legacy.obligations WHERE $pending;
        INSERT INTO assessments SELECT * FROM legacy.assessments WHERE $pending;
        INSERT INTO telos_migrations(name) SELECT 'legacy-obligations' WHERE $pending;");
}
sub transact {
    initialize();
    return StateDB::transaction($db,$_[0]);
}
sub read_rows {
    my ($sql) = @_;
    return [] unless -f $db || -s "$Runs::dir/telos-obligations.sqlite3";
    initialize();
    return StateDB::query($db,$sql,1);
}

sub admissions {
    my $where = 'a.project=' . project();
    $where .= ' AND a.state IN (' . join(',',map { quote($_) } @_) . ')' if @_;
    return @{read_rows("SELECT a.*,s.current_revision,s.title,
        (SELECT p.sequence FROM publications p WHERE p.project=a.project AND p.admission=a.id) AS publication_sequence
        FROM delivery_admissions a
        JOIN specs s ON s.id=a.spec_id WHERE $where ORDER BY a.seq;")};
}
sub admission_by_id {
    return read_rows("SELECT a.*,s.current_revision,s.title FROM delivery_admissions a
        JOIN specs s ON s.id=a.spec_id WHERE a.project=" . project() . ' AND a.id=' . quote($_[0]) . ';')->[0];
}
sub publication_events {
    my ($after,$through,$limit) = @_;
    $through //= 9223372036854775807;
    $limit //= 100;
    return @{read_rows("SELECT sequence, 'telos.spec.published' AS type, 1 AS version,
        'publication:' || sequence AS id, 'telos:spec:' || spec_id || ':' || revision AS subject,
        coalesce(operation_id,'publication:' || sequence) AS publication,
        instance,visit,approval,CASE WHEN admission IS NOT NULL THEN
            'telos:spec:' || spec_id || ':' || revision END AS criteria,admission
        FROM publications WHERE project=" . project() .
        " AND sequence > $after AND sequence <= $through ORDER BY sequence LIMIT $limit;")};
}

sub publication_frontier {
    return read_rows('SELECT coalesce(max(sequence),0) AS sequence FROM publications WHERE project=' . project() . ';')
        ->[0]{sequence} // 0;
}
sub reopen_admission {
    my ($id) = @_;
    transact("UPDATE delivery_admissions SET state='queued',source=NULL,reason=NULL WHERE project="
        . project() . ' AND id=' . quote($id) . " AND state='blocked';");
    return {admission=>$id,event=>'delivery_admission_reopened',state=>'queued'};
}

sub admission {
    my ($spec,$rev) = @_;
    return read_rows("SELECT a.*,s.current_revision FROM delivery_admissions a JOIN specs s ON s.id=a.spec_id WHERE a.project=" . project()
        . ' AND a.spec_id=' . quote($spec) . ' AND a.revision=' . quote($rev) . ';')->[0];
}

sub definitions {
    my ($spec,$rev) = @_;
    return read_rows('SELECT obligation AS id, scope, criterion FROM obligations WHERE project=' . project()
        . ' AND spec=' . quote($spec) . ' AND revision=' . quote($rev) . ' ORDER BY obligation;');
}

sub settle_admission {
    my ($id,$state,$source,$reason) = @_;
    transact("UPDATE delivery_admissions SET state=" . quote($state) . ',source=' . quote($source)
        . ',reason=' . quote($reason) . ' WHERE project=' . project() . ' AND id=' . quote($id) . " AND state='queued';");
    return {admission=>$id,event=>'delivery_admission_settled',state=>$state};
}

sub has_assessment {
    my $op = quote($_[0]);
    return @{read_rows("SELECT 1 FROM assessments WHERE project=" . project() . " AND operation=$op;")};
}

sub define {
    my ($spec,$rev,$id,$criterion,$scope) = @_;
    die "Invalid obligation, scope, or criterion\n" unless token($id) && text($scope) && text($criterion)
        && defined($rev) && $rev =~ /\A[1-9][0-9]{0,17}\z/;
    TelosInterview::rows('telos','spec','show','--id',$spec,'--revision',$rev);
    my $where = "project=" . project() . ' AND spec=' . quote($spec) . ' AND revision=' . quote($rev)
        . ' AND obligation=' . quote($id);
    my $editable = 'NOT EXISTS (SELECT 1 FROM delivery_admissions WHERE project=' . project()
        . ' AND spec_id=' . quote($spec) . ' AND revision=' . quote($rev) . ')';
    return transact(obligation_sql($spec,quote($rev),$id,$criterion,$scope,$editable)
        . "SELECT * FROM obligations WHERE $where;")->[0];
}

sub obligation_sql {
    my ($spec,$revision_sql,$id,$criterion,$scope,$filter) = @_;
    my ($p,$s,$o,$c,$path,$key) = map { quote($_) } (ProjectScope::key(),$spec,$id,$criterion,$scope,digest([$id,$criterion,$scope]));
    my $where = "project=$p AND spec=$s AND revision=$revision_sql AND obligation=$o";
    $filter //= '1';
    return "INSERT INTO obligations SELECT $p,$s,$revision_sql,$o,$c,$path,$key WHERE $filter ON CONFLICT DO NOTHING;"
        . StateDB::guard("obligation_" . substr(digest($id),0,24), "EXISTS (SELECT 1 FROM obligations WHERE $where AND fingerprint=$key)");
}

sub assess {
    my ($o,$source,$status,$evidence,$operation) = @_;
    die "Invalid satisfaction assessment\n" unless object_id($source)
        && $status =~ /\A(?:satisfied|unsatisfied|unknown)\z/
        && text($evidence) && text($operation);
    my ($p,$spec,$rev,$id,$fp,$s,$state,$ev,$op) = map { quote($_) }
        (ProjectScope::key(),@$o{qw(spec revision obligation fingerprint)},$source,$status,$evidence,$operation);
    return transact("INSERT INTO assessments(project,spec,revision,obligation,fingerprint,source,status,evidence,operation)
        VALUES($p,$spec,$rev,$id,$fp,$s,$state,$ev,$op) ON CONFLICT DO NOTHING;"
        . StateDB::guard('assessment_conflict',"EXISTS(SELECT 1 FROM assessments WHERE project=$p AND operation=$op
            AND spec=$spec AND revision=$rev AND obligation=$id AND fingerprint=$fp AND source=$s AND status=$state AND evidence=$ev)")
        . "SELECT * FROM assessments WHERE project=$p AND operation=$op;")->[0];
}

sub projection {
    my ($spec,$rev,$source) = @_;
    die "Invalid source commit\n" unless object_id($source);
    my $p = project();
    my ($s,$r,$oid) = map { quote($_) } ($spec,$rev,$source);
    return read_rows("SELECT o.*, $oid AS source, COALESCE(a.status,'unknown') AS status, a.evidence, a.operation,
        CASE WHEN a.seq IS NOT NULL THEN 'assessment'
             WHEN EXISTS(SELECT 1 FROM assessments p WHERE p.project=o.project AND p.spec=o.spec AND p.obligation=o.obligation)
             THEN 'stale_evidence' ELSE 'missing_evidence' END AS reason
        FROM obligations o LEFT JOIN assessments a ON a.seq=(
            SELECT max(b.seq) FROM assessments b WHERE b.project=o.project AND b.spec=o.spec
            AND b.obligation=o.obligation AND b.fingerprint=o.fingerprint AND b.source=$oid)
        WHERE o.project=$p AND o.spec=$s AND o.revision=$r ORDER BY o.obligation;");
}

1;
