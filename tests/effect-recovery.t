#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP;
use Test::More;
my $cli="$FindBin::Bin/../bin/recursive-servitor";
my $tmp=tempdir(CLEANUP=>1);
chdir $tmp or die $!;
local $ENV{XDG_STATE_HOME}="$tmp/state";
sub put { open my $f,'>',$_[0] or die $!; print {$f} $_[1]; close $f or die $! }
sub call {
    open my $f,'-|',$cli,@_ or die $!;
    my @out = map {decode_json($_)} <$f>;
    close $f or die "@_ failed";
    return $out[0];
}
put('adapter',<<'ADAPTER');
#!/usr/bin/env perl
use strict; use warnings; use JSON::PP;
my $q=decode_json(do {local $/; <STDIN>});
my $state='absent';
if(-e 'unobservable') { $state='unknown' }
elsif(-e 'destination') {
    open my $f,'<','destination' or die $!;
    $state=<$f> eq $q->{candidate} ? 'present' : 'conflict';
} elsif($ARGV[0] eq 'apply') {
    open my $f,'>','destination' or die $!; print {$f} $q->{candidate}; close $f;
    open my $log,'>>','writes' or die $!; print {$log} "$q->{operation_id}\n";
    $state='present';
}
print encode_json({state=>$state,target=>$q->{target},candidate=>$q->{candidate},release=>'published/1'});
ADAPTER
chmod 0700,'adapter';
put('policy',encode_json({definition=>'release',states=>{publish=>{effect=>{adapter=>'./adapter',target=>'release/1'},outcomes=>{published=>'finish'}}}}));
put('def',encode_json({initial=>'publish',states=>[qw(publish done)],terminal=>['done'],transitions=>[
    {from=>'publish',name=>'finish',to=>'done',requires=>[qw(candidate release)]}]}));
call(qw(workflow definition publish --id release --expected 0 --file def));
sub start { call(qw(workflow instance start --id),$_[0],qw(--definition release --revision 1 --ref candidate=abc)) }
sub step { call(qw(servitor step --policy policy)) }
start('first');
step(); step();
ok(!-e 'destination','intent recorded before external write');
like(call(qw(servitor action list --instance first))->{data}{effect}{digest},qr/^[0-9a-f]{64}$/,'intent pins the release adapter');
step(); # durable apply intent
my $action=call(qw(servitor action list --instance first));
is($action->{state},'effect_applying','safe to restart before apply');
my ($sqlite)=grep {-x $_} map {"$_/sqlite3"} split /:/,$ENV{PATH};
mkdir 'cut'; symlink "$FindBin::Bin/servitor-test-sqlite","$tmp/cut/sqlite3" or die $!;
{
    local $ENV{PATH}="$tmp/cut:$ENV{PATH}";
    local @ENV{qw(SERVITOR_TEST_SQLITE SERVITOR_TEST_CUT SERVITOR_TEST_CUT_MARKER)}=($sqlite,'effect_receipt',"$tmp/killed");
    system($cli,qw(servitor step --policy policy));
    ok(-e 'killed' && -e 'destination','controller killed after destination success before receipt');
}
is(step()->{event},'effect_receipt','fresh controller recovers observed destination');
step(); step(); step();
is(call(qw(workflow instance show --id first))->{state},'done','receipt advances workflow after restart');
open my $writes,'<','writes' or die $!;
is(scalar(grep {/./} <$writes>),1,'external effect applied once');
start('second'); put('destination','other'); step(); step();
like(step()->{detail},qr/conflict/,'conflicting remote revision is preserved');
open my $dest,'<','destination' or die $!;
is(scalar <$dest>,'other','conflicting remote unchanged');
my $conflict=call(qw(servitor action list --instance second));
my @abandon=(qw(servitor effect abandon --id),$conflict->{id},qw(--target release/1 --candidate abc --authority operator --reason preserve-existing-release));
call(@abandon);
is(step()->{event},'effect_abandoned','retirement releases reservation without publishing');
is(call(@abandon)->{reason},'preserve-existing-release','operator disposition replays');
is(call(qw(workflow instance show --id second))->{state},'publish','abandonment makes no claim of publication');
put('unobservable','');
start('third'); step(); step();
my $unknown=step();
like($unknown->{detail},qr/unknown/,'unobservable destination blocks');
my @confirm=(qw(servitor effect confirm --id),$unknown->{action},qw(--target release/1 --candidate abc --release published/1 --authority operator --reason independently-observed));
is(call(@confirm)->{authority},'operator','manual resolution attributes the supporting decision');
is(call(@confirm)->{release},'published/1','lost manual resolution receipt replays');
chdir '/'; done_testing();
