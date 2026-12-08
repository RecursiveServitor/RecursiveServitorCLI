#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use POSIX qw(_exit);

my $cli = "$FindBin::Bin/../bin/recursive-servitor";
my $tmp = tempdir(CLEANUP => 1);
local $ENV{XDG_STATE_HOME} = "$tmp/state";
sub rows {
    open my $fh, '-|', $cli, 'queue', @_ or die $!;
    my @out = map { decode_json($_) } <$fh>;
    close $fh or die "queue @_ failed";
    return @out;
}
sub one { my ($row) = rows(@_); return $row }
sub rejected { return system($cli, 'queue', @_) != 0 }
sub git_ok { system('git', @_) == 0 or die "git @_" }
git_ok('init', '-q', "$tmp/main");
chdir "$tmp/main" or die $!;
git_ok('-c','user.name=Test','-c','user.email=test@example.org','commit','-qm','base','--allow-empty');
git_ok('worktree','add','-q','--detach',"$tmp/tree");
git_ok('clone','-q','.',"$tmp/clone");
my $ref = "external:';\nrecord";
my $a = one('submit','--ref',$ref,'--provider','worker','--tag','linux','--tag','ui','--tag','ui');
my $b = one('submit','--ref',$ref,'--provider','review','--tag','ui','--after',$a->{id},'--after',$a->{id});
my $c = one('submit','--ref',$ref,'--provider','worker');
is_deeply($a->{tags},[qw(linux ui)],'tags form a set');
isnt($a->{id},$c->{id},'repeated references are distinct submissions');
is($a->{ref},$ref,'opaque reference round trips');
is_deeply($b->{prerequisites},[$a->{id}],'prerequisites form a set');
ok(!$b->{ready},'unfinished dependency blocks work');
is_deeply([map {$_->{id}} rows('list','--allow-tag','ui')],[$b->{id},$c->{id}],'allowed tags include empty set');
is(one('first','--untagged')->{id},$c->{id},'empty allowed tag set');
ok(!one('first','--provider','review','--ready'),'read filters intersect');
is(one('first','--provider','review','--no-ready')->{id},$b->{id},'readiness can be negated');
chdir "$tmp/tree" or die $!;
is(one('first')->{id},$a->{id},'linked checkout shares insertion order');
my $claim = one('claim','--tag','ui','--ready');
is($claim->{id},$a->{id},'claim selects first matching ready item');
ok(!exists(one('first','--id',$a->{id})->{token}),'read does not disclose claim token');
chdir "$tmp/clone" or die $!;
is_deeply([rows('list')],[],'separate clone has an empty queue');
ok(rejected('release','--id',$a->{id},'--override'),'foreign override is fenced');
ok(rejected('submit','--ref','bad','--provider','x','--after',$a->{id}),'foreign prerequisite rejected');
is_deeply([rows('list')],[],'failed submit leaves no item');
chdir "$tmp/main" or die $!;
one('release','--id',$a->{id},'--override');
my $again = one('claim');
is($again->{id},$a->{id},'release retains queue position');
isnt($again->{token},$claim->{token},'reclaim issues a fresh token');
ok(rejected('complete','--id',$a->{id},'--token',$claim->{token},'--result','late'),'stale completion rejected');
one('complete','--id',$a->{id},'--token',$again->{token},'--result',$ref);
is(one('first','--id',$a->{id})->{result},$ref,'prerequisite result by ID');
is(one('claim')->{id},$b->{id},'completion unblocks dependent');
one('fail','--id',$b->{id},'--override','--reason','test failure');
my $blocked = one('submit','--ref','blocked','--provider','review','--after',$b->{id});
ok(!one('claim','--id',$blocked->{id}),'failed prerequisite keeps dependent blocked');
ok(rejected('release','--id',$b->{id},'--override'),'override respects terminal state');

pipe(my $start,my $gate) or die $!;
my @children;
for my $n (1..8) {
    my $pid = fork() // die $!;
    if (!$pid) {
        close $gate;
        my $signal;
        sysread($start,$signal,1);
        open STDOUT,'>',"$tmp/out$n" or _exit(1);
        exec $cli,'queue','claim','--id',$c->{id} or _exit(1);
    }
    push @children,$pid;
}
close $start;
close $gate;
my @status;
for (@children) { waitpid($_,0); push @status,$? }
is_deeply(\@status,[(0)x8],'all contenders return normally');
my @winners = grep { -s $_ } glob("$tmp/out*");
is(scalar @winners,1,'exactly one process claims the item');

# Compare deterministic traces against an ordered in-memory queue.
chdir "$tmp/clone" or die $!;
srand 4153;
my @model;
for my $step (1..60) {
    my $op = int rand 4;
    if (!@model || $op == 0) {
        my $provider = int(rand 2) ? 'fast' : 'slow';
        my @deps = @model && rand() < .4 ? ($model[int rand @model]) : ();
        my $new = one('submit','--ref',"step $step",'--provider',$provider,
            map { ('--after',$_->{id}) } @deps);
        push @model,{id=>$new->{id},provider=>$provider,state=>'pending',deps=>\@deps};
    } elsif ($op == 1) {
        my $provider = int(rand 2) ? 'fast' : 'slow';
        my ($expected) = grep { $_->{state} eq 'pending' && $_->{provider} eq $provider
            && !grep { $_->{state} ne 'completed' } @{$_->{deps}} } @model;
        my $got = one('claim','--provider',$provider);
        is($got && $got->{id},$expected && $expected->{id},"claim at step $step");
        if ($expected) { $expected->{state}='claimed'; $expected->{token}=$got->{token} }
    } else {
        my @held = grep { $_->{state} eq 'claimed' } @model;
        if (@held) {
            my $held = $held[int rand @held];
            my $verb = (qw(complete release fail))[int rand 3];
            my @detail = $verb eq 'complete' ? ('--result','ok') : $verb eq 'fail' ? ('--reason','failed') : ();
            one($verb,'--id',$held->{id},'--token',$held->{token},@detail);
            $held->{state} = {complete=>'completed',release=>'pending',fail=>'failed'}->{$verb};
        }
    }
    is_deeply([map { [$_->{id},$_->{state},0+$_->{ready}] } rows('list')],
        [map { [$_->{id},$_->{state},($_->{state} eq 'pending' && !grep { $_->{state} ne 'completed' } @{$_->{deps}}) ? 1 : 0] } @model],
        "ordered state and readiness at step $step");
}
done_testing();
chdir '/' or die $!;
