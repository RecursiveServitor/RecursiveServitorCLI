#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path getcwd);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;
use Time::HiRes qw(time sleep);

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $tmp = tempdir(CLEANUP=>1);
END { chdir '/' }
local $ENV{XDG_STATE_HOME} = "$tmp/state";
local $ENV{PATH} = "$tmp:$ENV{PATH}";
local $ENV{DELIVERY_FIXTURE} = $tmp;
mkdir "$tmp/repo" or die $!;
chdir "$tmp/repo" or die $!;
sub put {
    open my $fh,'>:raw',$_[0] or die $!;
    print {$fh} $_[1];
    close $fh or die $!;
}
sub run {
    open my $fh,'-|',@_ or die $!;
    my @out = <$fh>;
    close $fh or die "@_ failed\n";
    return @out;
}
sub rows { map { decode_json($_) } run($cli,@_) }
sub one { my ($row)=rows(@_); return $row }
sub git {
    my @out = run('git',@_);
    chomp @out;
    return join "\n", @out;
}
git(qw(init -q));
git(qw(config user.name Fixture));
git(qw(config user.email fixture@example.test));
git(qw(commit -qm base --allow-empty));
my $base = git(qw(rev-parse HEAD));
put("$tmp/at","#!/bin/sh\nexec /bin/sh\n");
put("$tmp/codex", <<'MOCK');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
local $/;
my $input = <STDIN>;
my ($line) = $input =~ /^(\{"contracts".*\})$/m;
my $request = decode_json($line);
my ($path) = map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-last-message' } 0..$#ARGV;
my ($visit,$refs,$work) = @$request{qw(visit refs work)};
die "Wrong pinned spec" unless $work->{spec_revision} == 1 && $work->{spec_body} eq "Write a greeting.\n";
die "No acceptance criteria" unless $work->{criteria} =~ /pinned specification/;
my $result = {};
if ($visit eq 'implementing') {
    my $head = `git rev-parse HEAD`;
    $head =~ s/\n\z//;
    die "Wrong base" unless $head eq $refs->{base_commit};
    open my $file,'>','hello.txt' or die $!;
    print {$file} "Hello\n";
    close $file or die $!;
} elsif ($visit eq 'testing' || $visit eq 'reviewing') {
    my $body = `git show $refs->{candidate}:hello.txt`;
    die "Missing tested candidate" unless $body eq "Hello\n";
    $result->{candidate} = $refs->{candidate};
    if ($visit eq 'testing') { $result->{report} = 'Verified greeting in candidate' }
    else { die "Missing test report" unless $refs->{report}; $result->{verdict} = 'Approved greeting' }
} else { die "Unknown visit $visit" }
open my $out,'>',$path or die $!;
print {$out} encode_json({result=>{ok=>{refs=>$result,extra_refs=>[]}}});
close $out or die $!;
MOCK
chmod 0700, "$tmp/at", "$tmp/codex" or die $!;

put("$tmp/spec","Write a greeting.\n");
my $spec = one(qw(telos spec publish --title Greeting --body-file),"$tmp/spec");
my $op = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
my @start = (qw(telos implement --spec-id),$spec->{id},qw(--spec-revision 1 --operation-id),$op);
my $request = one(@start);
is($request->{state},'defining_work','request persists before the controller runs');
is($request->{refs}{base_commit},$base,'request pins the checkout at authorization');
my $id = $request->{id};
my $work_id = $request->{refs}{work_id};
my $branch = $request->{refs}{delivery_branch};
my $graph = one(qw(telos graph));
ok(grep($_->{key} eq "workflow:$id" && $_->{state} eq 'queued', @{$graph->{nodes}}), 'queued request is visible on the graph');
ok(grep($_->{from} eq $request->{refs}{spec} && $_->{to} eq "workflow:$id", @{$graph->{edges}}), 'queue is linked to its exact spec');
is(scalar(rows(qw(telos work list))),0,'queueing did not launch a task');
git(qw(commit -qm later --allow-empty));
my $later = git(qw(rev-parse HEAD));
put("$tmp/spec","An unrelated follow-up.\n");
one(qw(telos spec publish --id),$spec->{id},qw(--expected 1 --body-file),"$tmp/spec");
is_deeply(one(@start), $request, 'retry recovers the original receipt after HEAD and spec advance');
{
    local $ENV{SERVITOR_API_ERRORS}=1;
    system($cli,qw(telos implement --spec-id),$spec->{id},qw(--spec-revision 2 --operation-id),$op);
    is($? >> 8,49,'operation cannot be rebound to a different revision');
}
my $state;
my $deadline = time + 75;
while (time < $deadline) {
    my $step = one(qw(step));
    die $step->{detail} if ($step->{event}//'') eq 'blocked';
    $state = one(qw(workflow instance show --id),$id)->{state};
    last if $state eq 'done' || $state eq 'blocked';
    sleep .05 if $step->{status};
}
is($state,'done','controller prepares, implements, tests, reviews, and integrates');
is_deeply(one(@start),$request,'replay after integration returns the original receipt');
is(scalar(rows(qw(telos work list))),1,'one request produces one Work item');
my $work = one(qw(telos work show --id),$work_id);
is($work->{spec_revision},1,'Work remains pinned to the original spec revision');
is(git('show',"$branch:hello.txt"),'Hello','tested candidate is integrated into the local delivery branch');
is(git(qw(rev-parse HEAD)),$later,'delivery does not move the operator checkout');
cmp_ok(scalar(rows(qw(telos evidence list --work-id),$work_id)), '>=', 3, 'implementation, testing and review evidence are recorded');
$graph = one(qw(telos graph));
ok(grep($_->{from} eq "workflow:$id" && $_->{to} eq $work->{ref}, @{$graph->{edges}}), 'delivery links to its Work and evidence');
chdir '/' or die $!;
done_testing();
