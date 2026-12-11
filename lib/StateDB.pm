package StateDB;

use strict;
use warnings;
use Fcntl qw(LOCK_EX);
use File::Path qw(make_path);
use File::Temp ();
use JSON::PP qw(decode_json);
use Runs;

# Feed SQL on stdin so document bodies are not constrained by argv size.
# Keep temporary handles scoped to each query in long-running controllers.
sub query {
    my ($db, $sql, $readonly) = @_;
    my $input = File::Temp->new(TMPDIR => 1);
    print {$input} "PRAGMA foreign_keys=ON;\n", $sql, "\n" or die "SQLite input: $!\n";
    seek($input, 0, 0) or die "SQLite input: $!\n";
    my $errors = File::Temp->new(TMPDIR => 1);
    my $pid = open my $pipe, '-|';
    die "Fork SQLite: $!\n" unless defined $pid;
    if (!$pid) {
        open STDERR, '>&', $errors or die "SQLite stderr: $!\n";
        open STDIN, '<&', $input or die "SQLite stdin: $!\n";
        exec 'sqlite3', ($readonly ? '-readonly' : ()), '-batch', '-bail',
            '-cmd', '.timeout 10000', '-json', $db or die "sqlite3: $!\n";
    }
    local $/;
    my $out = <$pipe> // '';
    unless (close $pipe) {
        seek($errors, 0, 0) or die "SQLite errors: $!\n";
        my $error = <$errors> // "sqlite3 failed\n";
        if ($error =~ /(?:database is locked|database table is locked|database schema is locked)/i) {
            print STDERR "$db: database is busy\n";
            exit 75;
        }
        if ($ENV{SERVITOR_API_ERRORS} && $error =~ /CHECK constraint failed: (?:instance_start_conflict|transition_replay_conflict|transition_state_or_reference_conflict|decision_request_conflict|decision_response_conflict)\b/) {
            print STDERR $error; exit 49;
        }
        die $error;
    }
    return length($out) ? decode_json($out) : [];
}

sub transaction {
    my ($db, $sql) = @_;
    return query($db, "BEGIN IMMEDIATE;\n$sql\nCOMMIT;", 0);
}

sub init {
    my ($db, $schema_path, $target, $serialize) = @_;
    $target //= 1;
    my $version = -f $db ? query($db, 'PRAGMA user_version;', 1)->[0]{user_version} : 0;
    return if $version == $target;
    make_path($Runs::dir);
    my $lock;
    if ($serialize) {
        open $lock, '>>', "$db.schema.lock" or die "Schema lock: $!\n";
        flock($lock, LOCK_EX) or die "Schema lock: $!\n";
        $version = -f $db ? query($db, 'PRAGMA user_version;', 1)->[0]{user_version} : 0;
        return if $version == $target;
    }
    die "$db: unsupported schema version $version\n" if $version < 0 || $version > $target;
    open my $fh, '<', $schema_path or die "$schema_path: $!\n";
    local $/;
    StateDB::transaction($db, <$fh>);
}

# A named CHECK failure aborts the transaction, including any earlier writes.
sub guard {
    my ($name, $condition) = @_;
    return "CREATE TEMP TABLE guard_$name (ok INTEGER CONSTRAINT $name CHECK (ok=1));
            INSERT INTO guard_$name VALUES(CASE WHEN ($condition) THEN 1 ELSE 0 END);";
}

1;
