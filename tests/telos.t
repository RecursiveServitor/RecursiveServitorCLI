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

sub call_cli {
    open my $fh, '-|', $cli, @_ or die $!;
    my @out = map { decode_json($_) } <$fh>;
    close $fh or die "recursive-servitor @_ failed";
    return @out;
}
sub telos { return call_cli('telos', @_); }
sub one { my ($row) = telos(@_); return $row; }
sub rejected {
    my $pid = fork() // die $!;
    if (!$pid) {
        open STDERR, '>', '/dev/null' or _exit(1);
        open STDOUT, '>', '/dev/null' or _exit(1);
        exec $cli, 'telos', @_ or _exit(1);
    }
    waitpid($pid, 0);
    return $? >> 8;
}
sub git_ok { system('git', @_) == 0 or die "git @_\n"; }
sub document {
    my ($name, $body) = @_;
    open my $fh, '>:raw', "$tmp/$name.md" or die $!;
    print {$fh} $body;
    close $fh or die $!;
    return "$tmp/$name.md";
}

git_ok('init', '-q', "$tmp/main");
chdir "$tmp/main" or die $!;
git_ok('-c','user.name=Test','-c','user.email=test@example.org','commit','-qm','base','--allow-empty');
git_ok('worktree','add','-q','--detach',"$tmp/tree");
git_ok('clone','-q','.',"$tmp/clone");

my $spec_md = "# A's spec\n\nDetails \x{c3}\x{a6}\n" . ('x' x 140_000);
my $source = document('spec', $spec_md);
my $new_source = document('spec2', "# Updated\n");
my $first = document('first', "# Implement\nKeep these instructions.\n");
my $second = document('second', "# Implement differently\n");
my $criteria = document('criteria', "- Provide an artifact\n");
my $rationale = document('rationale', "The report covers the criteria.\n");

is_deeply([telos('spec','list')], [], 'fresh project has no specs');
my $spec = one('spec','publish','--title',"Plan's title",'--body-file',$source);
is($spec->{body}, decode_json(encode_json("# A's spec\n\nDetails \x{e6}\n" . ('x' x 140_000))), 'large UTF-8 Markdown round trips');
my $sid = $spec->{id};
my $w1 = one('work','create','--spec-id',$sid,'--spec-revision',1,
    '--instructions-file',$first,'--criteria-file',$criteria);
my $wid = $w1->{id};
my ($queued) = call_cli('queue','submit','--ref',$w1->{ref},'--provider','worker');
one('spec','publish','--id',$sid,'--expected',1,'--body-file',$new_source);
ok(rejected('spec','publish','--id',$sid,'--expected',1,'--body-file',$source), 'stale publication rejected');
is(one('spec','show','--id',$sid)->{revision}, 2, 'latest spec revision is 2');
is(one('spec','show','--id',$sid,'--revision',1)->{body}, $spec->{body}, 'spec revision 1 retained');
my $w2 = one('work','revise','--id',$wid,'--expected',1,
    '--instructions-file',$second,'--criteria-file',$criteria);
ok(rejected('work','supersede','--id',$wid,'--expected',1), 'stale supersession rejected');

chdir "$tmp/tree" or die $!;
my ($claim) = call_cli('queue','claim');
is($claim->{id}, $queued->{id}, 'linked worktree shares queue');
my $input = one('resolve','--ref',$claim->{ref});
is($input->{revision}, 1, 'queued reference resolves pinned work revision');
is($input->{spec_revision}, 1, 'work remains pinned to source spec revision');
is($input->{spec_body}, $spec->{body}, 'resolve returns source Markdown');
is($input->{instructions}, $w1->{instructions}, 'resolve returns pinned instructions');
my @create = ('execution','create','--id','old-attempt','--ref',$w1->{ref});
is(one(@create)->{status}, 'pending', 'historical revision can record a new attempt');
is(one(@create)->{status}, 'pending', 'creation replay returns same attempt');
ok(rejected('execution','create','--id','old-attempt','--ref',$w2->{ref}), 'execution identity cannot be rebound');
my @update = ('execution','update','--id','old-attempt','--status','succeeded',
    '--queue-id',$queued->{id},'--run-id','run-1','--ended-at',200);
is(one(@update)->{status}, 'succeeded', 'terminal observation can arrive before start');
is(one(@update)->{ended_at}, 200, 'identical update replay succeeds');
is(one('execution','update','--id','old-attempt','--started-at',100)->{started_at}, 100, 'late metadata attaches');
ok(rejected('execution','update','--id','old-attempt','--status','running'), 'terminal status cannot regress');
ok(rejected('execution','update','--id','old-attempt','--run-id','wrong'), 'known metadata cannot be replaced');
my $old = one('evidence','add','--execution-id','old-attempt','--kind','commit','--ref','abc123');
call_cli('queue','complete','--id',$queued->{id},'--token',$claim->{token},'--result',$old->{ref});
is(one('work','show','--id',$wid)->{state}, 'open', 'queue completion leaves Telos work open');

one('execution','create','--id','new-attempt','--ref',$w2->{ref});
one('execution','update','--id','new-attempt','--status','running','--started-at',300);
one('execution','update','--id','new-attempt','--status','failed','--ended-at',400);
my $new = one('evidence','add','--execution-id','new-attempt','--kind','report','--ref','artifact:test-results');
my @accept = ('work','accept','--id',$wid,'--rationale-file',$rationale);
ok(rejected(@accept,'--expected',1,'--evidence',$old->{id}), 'stale revision cannot be accepted');
ok(rejected(@accept,'--expected',2,'--evidence',$old->{id},'--evidence',$new->{id}), 'mixed revision evidence rejected');
is(one('work','show','--id',$wid)->{state}, 'open', 'failed acceptance leaves item open');
one('execution','create','--id','unobserved','--ref',$w2->{ref});
my $accepted = one(@accept,'--expected',2,'--evidence',$new->{id},'--authority','policy:release-1');
is($accepted->{authority},'policy:release-1','acceptance preserves declared authority');
is_deeply($accepted->{evidence_ids}, [$new->{id}], 'failed execution can supply evidence despite another pending execution');
is_deeply(one('work','acceptance','--id',$wid), $accepted, 'acceptance retains rationale and evidence');
is(one('work','list','--state','accepted','--spec-id',$sid,'--spec-revision',1)->{id},$wid,'work filters combine');
is(scalar(telos('execution','list','--work-id',$wid)), 3, 'all execution attempts retained');
is(scalar(telos('evidence','list','--work-id',$wid)), 2, 'all evidence retained');

chdir "$tmp/clone" or die $!;
is_deeply([telos('spec','list')], [], 'separate clone has its own scope');
ok(rejected('resolve','--ref',$w2->{ref}), 'foreign reference cannot resolve');
ok(rejected('work','create','--spec-id',$sid,'--spec-revision',1,
    '--instructions-file',$first,'--criteria-file',$criteria), 'foreign spec cannot source work');
ok(rejected('execution','update','--id','new-attempt','--status','failed'), 'foreign execution cannot be updated');
is_deeply([telos('evidence','list','--work-id',$wid)], [], 'foreign evidence hidden');

chdir "$tmp/main" or die $!;
my $another = one('work','create','--spec-id',$sid,'--spec-revision',2,
    '--instructions-file',$first,'--criteria-file',$criteria);
pipe(my $start,my $gate) or die $!;
my @children;
for my $n (1..2) {
    my $pid = fork() // die $!;
    if (!$pid) {
        close $gate;
        my $signal;
        sysread($start,$signal,1);
        open STDOUT,'>',"$tmp/revision$n" or _exit(1);
        open STDERR,'>',"$tmp/revision-errors$n" or _exit(1);
        exec $cli,'telos','work','revise','--id',$another->{id},'--expected',1,
            '--instructions-file',$second,'--criteria-file',$criteria or _exit(1);
    }
    push @children,$pid;
}
close $start;
close $gate;
my @status;
for (@children) { waitpid($_,0); push @status,$? >> 8 }
is(scalar(grep { $_ == 0 } @status), 1, 'only one concurrent write wins the revision check');
is(one('work','show','--id',$another->{id})->{revision}, 2, 'concurrent writers publish one revision');
one('work','supersede','--id',$another->{id},'--expected',2);
is(one('resolve','--ref',$another->{ref})->{state}, 'superseded', 'supersession preserves resolution');

chdir '/' or die $!;
done_testing();
