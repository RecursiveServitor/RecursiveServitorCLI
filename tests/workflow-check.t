#!/usr/bin/env perl
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;

my $cli = abs_path("$FindBin::Bin/../bin/servitor");
my $dir = tempdir(CLEANUP=>1);
local $ENV{XDG_STATE_HOME} = "$dir/live-state";
chdir $dir or die $!;
END { chdir '/' }
system(qw(git init -q)) == 0 or die;
system(qw(git -c user.name=test -c user.email=test@example.test commit --allow-empty -qm initial)) == 0 or die;

sub put {
    my ($path,$body) = @_;
    open my $fh,'>:raw',$path or die $!;
    print {$fh} $body or die $!;
    close $fh or die $!;
}

sub check {
    my (@args) = @_;
    open my $fh,'-|',$cli,'workflow','check',@args or die $!;
    my $report = decode_json(scalar <$fh>);
    my $status = close($fh) ? 0 : $? >> 8;
    return ($status,$report);
}

make_path('.servitor');
put('.servitor/workflows.json',encode_json({version=>1,workflows=>{example=>'example.json'}}));
my $artifact = {
    version=>1,id=>'example',
    definition=>{initial=>'audit',states=>[qw(audit done)],terminal=>['done'],transitions=>[
        {name=>'finish',from=>'audit',to=>'done',requires=>['receipt']},
    ]},
    policy=>{states=>{audit=>{executor=>'executor',outcomes=>{ok=>'finish'}}}},
};
put('executor',<<'EXECUTOR');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
my $request = decode_json(do { local $/; <STDIN> });
die "Unexpected fixture visit\n" unless $request->{visit} eq 'audit';
die "Probe can see the live checkout\n" if -e $request->{refs}{host_only};
open my $write,'>','scratch-output' or die $!;
close $write or die $!;
my $contract = '{"ok":["receipt"]}';
if ($request->{refs}{mode} eq 'file') {
    open my $fh,'>','contract.json' or die $!;
    print {$fh} $contract;
    close $fh or die $!;
    $contract = 'contract.json';
}
$ENV{SERVITOR_RESULT_CONTRACT} = $contract;
exec 'node','/servitor/lib/copilot-sdk/run.mjs','copilot' or die $!;
EXECUTOR
chmod 0700,'executor' or die $!;
put('example.json',encode_json($artifact));
my ($status,$report) = check('example');
is($status,0,'valid workflow passes static checks');
is_deeply($report->{stages},[{workflow=>'example',stage=>'audit',validation=>'validated',startup=>'not_exercised'}],
    'static validation makes no claim about startup');
ok(!-e $ENV{XDG_STATE_HOME},'static checking creates no project state');

$artifact->{policy}{states}{audit}{outcomes}{ok} = 'nonexistent';
put('example.json',encode_json($artifact));
($status,$report) = check('example');
is($status,1,'undeclared outcome transition fails');
like($report->{error},qr/outcome 'ok' names an unknown transition/,'reports the exact policy error');

$artifact->{policy}{states}{audit}{outcomes}{ok} = 'finish';
$artifact->{definition}{transitions}[0]{to} = 'nonexistent';
put('example.json',encode_json($artifact));
($status,$report) = check('example');
is($status,1,'the workflow compiler rejects an undeclared destination');
like($report->{error},qr/undeclared state/,'compiler diagnostic survives the check');
$artifact->{definition}{transitions}[0]{to} = 'done';
put('example.json',encode_json($artifact));

my ($bubblewrap) = grep { -x $_ } map { "$_/bwrap" } split /:/,$ENV{PATH};
SKIP: {
    skip 'startup probe requires Bubblewrap and Linux namespaces', 10 unless $bubblewrap
        && system($bubblewrap,'--unshare-all','--ro-bind','/','/','--','/bin/true') == 0;
    put('.git/info/exclude',"host-only\n");
    put('host-only','outside the sandbox');
    put('refs.json',encode_json({mode=>'inline',host_only=>"$dir/host-only"}));
    ($status,$report) = check('example','--probe','audit','--refs-file','refs.json');
    is($status,1,'probe rejects an inline result contract');
    my ($stage) = @{$report->{stages}};
    is($stage->{startup},'failed','failure comes from the provider startup boundary');
    like($stage->{detail},qr/SERVITOR_RESULT_CONTRACT must be a result-contract file path/,
        'reports how to fix the SDK contract');
    ok(!-e 'scratch-output','executor writes stay outside the live checkout');

    put('refs.json',encode_json({mode=>'file',host_only=>"$dir/host-only"}));
    ($status,$report) = check('example','--probe','audit','--refs-file','refs.json');
    is($status,0,'file-based contract reaches provider startup successfully');
    is($report->{stages}[0]{startup},'exercised','records that the provider boundary was exercised');
    ok(!-e 'contract.json','contract file stays within the disposable checkout');
    ok(!-e $ENV{XDG_STATE_HOME},'startup check creates no live project state');

    put('executor',"#!/bin/sh\nexit 0\n");
    ($status,$report) = check('example','--probe','audit');
    is($status,1,'successful executor exit alone does not count as a passing probe');
    is($report->{stages}[0]{startup},'not_exercised','reports a probe that never reached the provider');
}
done_testing();
