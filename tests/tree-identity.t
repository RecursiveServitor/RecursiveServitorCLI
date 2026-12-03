#!/usr/bin/perl
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use Test::More;

my $seed = $ENV{RSCLI_TEST_SEED} // int(rand(1_000_000_000));
die "Expected numeric RSCLI_TEST_SEED" unless $seed =~ /\A[0-9]+\z/;
srand($seed);
note "RSCLI_TEST_SEED=$seed";
my $dir = tempdir(CLEANUP => 1);
chdir $dir or die $!;
delete @ENV{grep { /^RECURSIVE_SERVITOR_CLI_/ } keys %ENV};
$ENV{PATH} = "$dir:$FindBin::Bin/../bin:$ENV{PATH}";
$ENV{XDG_STATE_HOME} = "$dir/state";

sub put {
    my ($path, $body) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $body or die $!;
    close $fh or die $!;
}
put('at', "#!/bin/sh\nexec /bin/sh\n");
put('codex', "#!/bin/sh\nset -eu\ncat > prompt-\$NODE\nexec sh children-\$NODE\n");
chmod(0755, 'at', 'codex') == 2 or die $!;
put('Reviewer.md', "Review instructions\n");
put('Worker.md', "Worker instructions\n");

for my $tree (0..2) {
    my $depth = 2 + int rand 3;
    my $budget = $tree == 2 ? 'unbounded' : $depth;
    my $generation = int rand 10;
    my @nodes;
    my @trace;
    for my $i (0..7) {
        my $id = "$tree-$i";
        my @parents = grep { $_->{level} < $depth } @nodes;
        # Guarantee two siblings before sampling the remaining topology.
        my $parent = $i <= 2 ? $nodes[0] : $parents[int rand @parents];
        my $level = $parent ? $parent->{level} + 1 : 0;
        my $reuse = $parent && ($i <= 2 || int rand 2);
        my @args = $reuse ? ('--reuse') : ('--provider', 'codex', '--prompt', 'task');
        my ($name, $role);
        if (!$reuse && ($i == 0 ? $tree != 0 : int rand 2)) {
            $name = (qw(Reviewer Worker))[int rand 2];
            $role = "$name.md";
            push @args, '--role', $role;
        }
        if ($i > 2 && int(rand(3)) == 0) {
            $name = "Task-$id";
            push @args, '--name', $name;
        }
        my $counter = 1;
        if (!defined($name) && $parent) {
            $name = $parent->{name};
            $counter = $parent->{counter} + 1;
        }
        $role = $parent->{role} if $reuse;
        push @args, '--generation', $generation, '--countdown', $budget unless $parent;
        my $command = "NODE=$id recursive-servitor schedule @args";
        push @trace, ($parent ? $parent->{id} : 'root') . " -> $command";
        push @{$parent->{children}}, $command if $parent;
        push @nodes, {id => $id, command => $command, children => [], level => $level,
            role => $role, name => $name, counter => $counter};
    }
    for my $node (@nodes) {
        put("children-$node->{id}", join("\n", 'set -e', @{$node->{children}}, ''));
    }
    my $trace = "RSCLI_TEST_SEED=$seed\n" . join("\n", @trace);
    system($nodes[0]{command}) == 0 or BAIL_OUT("Scheduling failed: $trace");
    for my $node (@nodes) {
        open my $fh, '<', "prompt-$node->{id}" or BAIL_OUT("Missing prompt: $trace");
        my @fields = map { chomp; $_ } grep { /^(Generation|Countdown|Name|Role): / } <$fh>;
        my $label = defined $node->{name} ? "$node->{name} #$node->{counter}" : '(unnamed)';
        my $remaining = $budget eq 'unbounded' ? $budget : $budget - $node->{level};
        is_deeply(\@fields, [
            'Generation: ' . ($generation + $node->{level}), "Countdown: $remaining",
            "Name: $label", 'Role: ' . ($node->{role} // '(none)'),
        ], "executor identity for $node->{id}") or diag $trace;
    }
}
done_testing();
