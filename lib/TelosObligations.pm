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

my $db = "$Runs::dir/telos-obligations.sqlite3";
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
sub transact {
    StateDB::init($db,dirname(__FILE__) . '/telos-obligations.sql');
    return StateDB::transaction($db,$_[0]);
}
sub read_rows { -f $db ? StateDB::query($db,$_[0],1) : [] }
sub has_assessment {
    my $op = quote($_[0]);
    return @{read_rows("SELECT 1 FROM assessments WHERE project=" . project() . " AND operation=$op;")};
}

sub define {
    my ($spec,$rev,$id,$criterion,$scope) = @_;
    die "Invalid obligation, scope, or criterion\n" unless token($id) && text($scope) && text($criterion)
        && defined($rev) && $rev =~ /\A[1-9][0-9]{0,17}\z/;
    TelosInterview::rows('telos','spec','show','--id',$spec,'--revision',$rev);
    my $fingerprint = digest([$id,$criterion,$scope]);
    my ($p,$s,$r,$o,$c,$path,$key) = map { quote($_) } (ProjectScope::key(),$spec,$rev,$id,$criterion,$scope,$fingerprint);
    my $where = "project=$p AND spec=$s AND revision=$r AND obligation=$o";
    return transact("INSERT INTO obligations VALUES($p,$s,$r,$o,$c,$path,$key) ON CONFLICT DO NOTHING;"
        . StateDB::guard('obligation_conflict',"EXISTS(SELECT 1 FROM obligations WHERE $where AND fingerprint=$key)")
        . "SELECT * FROM obligations WHERE $where;")->[0];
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
