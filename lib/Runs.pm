package Runs;
use strict;
use warnings;
use JSON::PP;
use Cwd qw(abs_path);
use File::Path qw(make_path);
our $dir = ($ENV{XDG_STATE_HOME} || "$ENV{HOME}/.local/state") . '/recursiveservitorcli';
our $db = "$dir/runs.sqlite3";
sub quote_sql {
    my ($s) = @_;
    return 'NULL' unless defined $s;
    $s =~ s/'/''/g;
    return "'$s'";
}
sub query {
    my ($read, $sql) = @_;
    open my $pipe, '-|', 'sqlite3', ($read ? '-readonly' : ()), '-batch', '-bail',
        '-cmd', '.timeout 10000', '-json', $db, $sql or die "sqlite3: $!";
    local $/;
    my $out = <$pipe>;
    close $pipe or die "sqlite3 failed\n";
    return length($out // '') ? decode_json($out) : [];
}
sub project {
    my $path = abs_path('.');
    my $p = $path;
    while (1) {
        return $p if -e "$p/.git";
        last if $p eq '/';
        $p =~ s{/[^/]+$}{};
        $p ||= '/';
    }
    return $path;
}
sub identity {
    my ($pid) = @_;
    return '' unless defined $pid && $pid =~ /^\d+$/;
    open my $boot, '<', '/proc/sys/kernel/random/boot_id' or return '';
    chomp(my $id = <$boot>);
    open my $stat, '<', "/proc/$pid/stat" or return '';
    local $/;
    my $line = <$stat> // '';
    $line =~ s/^.*\) //s or return '';
    my @fields = split ' ', $line;
    return '' if !$fields[19] || $fields[0] eq 'Z';
    return "$id/$fields[19]";
}
1;
