#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use Cwd qw(abs_path);
use JSON::PP;
use Test::More;
my $cli=abs_path("$FindBin::Bin/../bin/servitor");
my $tmp=tempdir(CLEANUP=>1);
local $ENV{XDG_STATE_HOME}="$tmp/state";
local $ENV{FIXTURE}=$tmp;
local $ENV{TEST_CLI}=$cli;
local $ENV{PATH}="$tmp:$ENV{PATH}";
chdir $tmp or die $!;
sub put {open my $f,'>',$_[0] or die $!;print {$f} $_[1];close $f or die $!}
sub rows {open my $f,'-|',$cli,@_ or die $!;my @out=map {decode_json($_)} <$f>;close $f or die "@_ failed";return @out}
sub one { my ($one)=rows(@_);return $one }
sub step {one(qw(step --policy policy))}
system(qw(git init -q))==0 or die;
system(qw(git -c user.name=test -c user.email=test@localhost commit -qm base --allow-empty))==0 or die;
put('at', <<'AT');
#!/bin/sh
set -eu
cat > "$FIXTURE/job"
(
  for i in $(seq 1 400); do
    if [ -f "$FIXTURE/release" ]; then exec sh "$FIXTURE/job"; fi
    sleep .05
  done
) </dev/null > "$FIXTURE/child-log" 2>&1 &
echo 'job 1 at now' >&2
AT
put('copilot',"#!/bin/sh\ncat >/dev/null\necho child > child.txt\n");
put('executor', <<'EX');
#!/usr/bin/env perl
use strict;
use JSON::PP;
use Cwd qw(getcwd);
my $r=decode_json(do {local $/;<STDIN>});
die "cwd" unless getcwd() eq $r->{cwd} && getcwd() ne $ENV{FIXTURE};
if ($r->{visit} eq 'first') {
    open my $f,'>','worker.txt' or die;print {$f} 'unfinished';close $f;
    system($ENV{TEST_CLI},qw(schedule --generation 0 --countdown 0 --provider copilot --prompt child))==0 or die;
} else {
    die "lost handoff" unless -f 'worker.txt' && -f 'child.txt';
    system(qw(git add worker.txt child.txt))==0 or die;
    system(qw(git -c user.name=test -c user.email=test@localhost commit -qm delivered))==0 or die;
    system(qw(git branch delivered HEAD))==0 or die;
}
print encode_json({outcome=>'ok',refs=>{}}),"\n";
EX
chmod 0700,qw(at copilot executor);
put('md','task');
my $spec=one(qw(telos spec publish --title Test --body-file md));
my $work=one(qw(telos work create --spec-id),$spec->{id},qw(--spec-revision 1 --instructions-file md --criteria-file md));
put('def',encode_json({initial=>'first',states=>[qw(first second waiting done)],terminal=>['done'],transitions=>[
    {from=>'first',name=>'hand',to=>'second'}, {from=>'second',name=>'wait',to=>'waiting'},
    {from=>'waiting',name=>'end',to=>'done'}]}));
one(qw(workflow definition publish --id flow --expected 0 --file def));
put('policy',encode_json({definition=>'flow',states=>{
    first=>{executor=>"$tmp/executor",outcomes=>{ok=>'hand'}},
    second=>{executor=>"$tmp/executor",outcomes=>{ok=>'wait'}}}}));
one(qw(workflow instance start --id instance --definition flow --revision 1 --ref),"work=$work->{ref}");
my $first;
for (1..50) {
    step(); ($first)=rows(qw(action list --instance instance));
    last if $first && $first->{state} eq 'result_recorded';select undef,undef,undef,.03;
}
is($first->{state},'result_recorded','local executor returned after queuing a child');
my $cwd=$first->{data}{cwd};
for (1..3) {step()}
is(one(qw(workflow instance show --id instance))->{state},'first','queued writer holds handoff');
put('release','');
for (1..80) {
    my $r=step();die $r->{detail} if ($r->{event}//'') eq 'blocked';
    last if one(qw(workflow instance show --id instance))->{state} eq 'waiting';
    select undef,undef,undef,.03;
}
is(one(qw(workflow instance show --id instance))->{state},'waiting','successor receives both executor and child edits');
my @actions=rows(qw(action list --instance instance));
is($actions[-1]{data}{cwd},$cwd,'sequential visits have the same on-disk workspace');
put('.git/info/exclude',"node_modules/\n");
mkdir "$cwd/node_modules" or die $!;
put("$cwd/node_modules/generated.js",'generated dependency');
put("$cwd/retained-local.txt",'uncommitted source');
my $ev=one(qw(telos evidence list --work-id),$work->{id});
one(qw(telos work accept --id),$work->{id},qw(--expected 1 --evidence),$ev->{id},qw(--rationale-file md));
is(step()->{event},'workspace_remove_requested','accepted task requests cleanup while its workflow is active');
my $blocked = step();
is($blocked->{event},'blocked','the controller reports the first cleanup failure');
like($blocked->{detail},qr/Task has (?:unretained edits|edits outside the retained checkpoint)/,'cleanup still blocks on unretained source');
is(one(qw(workspace list))->{blocker},$blocked->{detail},'cleanup blocker remains inspectable');

sub cleanup_due {
    system('sqlite3',"$tmp/state/servitor/servitor.sqlite3",
        "UPDATE task_workspaces SET retry_at=0 WHERE task='$work->{id}'")==0 or die 'expedite retry';
}
cleanup_due();
isnt(step()->{event}//'','blocked','the same failure does not emit another event');
ok(-f "$cwd/retained-local.txt",'cleanup preserves the uncommitted source');
unlink "$cwd/retained-local.txt" or die $!;
step();
ok(-d $cwd,'an unchanged blocker backs off before retrying cleanup');
cleanup_due();
ok(-f "$cwd/node_modules/generated.js",'ignored build output still exists before cleanup');
is(step()->{event},'workspace_removed','cleanup succeeds with ignored output once unretained source is removed');
ok(!-e $cwd,'cleanup removes the workspace and its ignored output while the workflow remains active');
my $receipt = one(qw(workspace list));
is($receipt->{state},'removed','cleanup receipt is durable');
is($receipt->{blocker},undef,'successful cleanup clears the blocker');
chdir '/';done_testing();
