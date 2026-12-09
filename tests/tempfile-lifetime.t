#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Temp qw(tempdir);
use ProviderCommand;
use StateDB;
use Test::More;

my $dir = tempdir(CLEANUP => 1);
local $ENV{TMPDIR} = $dir;
my $db = "$dir/test.sqlite3";
StateDB::transaction($db, "CREATE TABLE sample (id INTEGER); INSERT INTO sample VALUES (1);");

sub descriptors {
    my @fds = glob("/proc/$$/fd/*");
    return scalar @fds;
}

my $baseline = descriptors();
for (1..32) {
    StateDB::query($db, 'SELECT id FROM sample;', 1);
    eval { StateDB::query($db, 'SELECT id FROM missing;', 1) };
    die "Expected a SQLite error" unless $@ =~ /no such table/;
}
is(descriptors(), $baseline, 'SQLite releases temporary handles after success and failure');

for (1..32) {
    ProviderCommand::invoke({project_dir=>$dir, provider=>'/bin/echo'}, '{"state":"ready"}', {}, 'Fixture');
    eval { ProviderCommand::invoke({project_dir=>$dir, provider=>'/bin/false'}, 'fail', {}, 'Fixture') };
    die "Expected a provider error" unless $@ =~ /Fixture fail failed/;
}
is(descriptors(), $baseline, 'Provider commands release temporary handles after success and failure');

done_testing();
