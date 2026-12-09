#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP;
use Test::More;
use Time::HiRes qw(time sleep);
my $cli="$FindBin::Bin/../bin/recursive-servitor";
my $tmp=tempdir(CLEANUP=>1);
chdir $tmp or die $!;
local $ENV{XDG_STATE_HOME}="$tmp/state";
sub put {open my $f,'>',$_[0] or die $!;print {$f} $_[1];close $f or die $!}
sub out {open my $f,'-|',@_ or die $!; local $/;my $s=<$f>//'';close $f or die "@_";$s =~ s/\n\z//;return $s}
sub git {return out('git',@_)}
sub rows {return map {decode_json($_)} split /\n/,out($cli,@_)}
sub one {my ($r)=rows(@_);return $r}
git(qw(init -q -b main)); git(qw(config user.name Test));git(qw(config user.email test@example.org));
put('rule','initial');git(qw(add rule));git(qw(commit -qm base));
my $base=git(qw(rev-parse HEAD));git(qw(branch delivered));
sub sibling {
    my ($branch,$contents)=@_;
    git('switch','-q','-c',$branch,$base);
    put('rule',$contents);git(qw(add rule));git('commit','-qm',$branch);
    return git(qw(rev-parse HEAD));
}
my $a=sibling('one','first'); my $b=sibling('two','second');
git(qw(switch -q main));
put('spec','initial requirement');
my $spec=one(qw(telos spec publish --title Test --body-file spec));
sub work {return one(qw(telos work create --spec-id),$spec->{id},'--spec-revision',$_[0],qw(--instructions-file spec --criteria-file spec))}
my $w=work(1);
put('adapter',<<'ADAPTER');
#!/usr/bin/env perl
use strict;use warnings;use JSON::PP;
my $r=decode_json(do {local $/;<STDIN>});my $candidate=$r->{refs}{candidate};
open my $f,'-|','git','show',"$candidate:rule" or die $!;
my $rule=do {local $/;<$f>};close $f or die "missing candidate";
my $field=$r->{visit} eq 'testing' ? 'report' : 'verdict';
print encode_json({outcome=>'pass',refs=>{candidate=>$candidate,$field=>"Observed rule: $rule"}});
ADAPTER
chmod 0700,'adapter';
put('def',encode_json({initial=>'testing',states=>[qw(testing reviewing integrating done)],terminal=>['done'],transitions=>[
    {from=>'testing',name=>'tests_passed',to=>'reviewing',requires=>[qw(candidate report)]},
    {from=>'reviewing',name=>'approve',to=>'integrating',requires=>[qw(candidate verdict)]},
    {from=>'integrating',name=>'retry_integration',to=>'integrating',requires=>['candidate']},
    {from=>'integrating',name=>'retest',to=>'testing',requires=>['candidate']},
    {from=>'integrating',name=>'finish',to=>'done',requires=>['integrated_commit']}]}));
put('policy',encode_json({definition=>'delivery',states=>{
    testing=>{executor=>'./adapter',outcomes=>{pass=>'tests_passed'}},
    reviewing=>{executor=>'./adapter',outcomes=>{pass=>'approve'}},
    integrating=>{publish_ref=>'refs/heads/delivered',outcomes=>{integrated=>'finish'}}}}));
one(qw(workflow definition publish --id delivery --expected 0 --file def));
sub start {one(qw(workflow instance start --id),$_[0],qw(--definition delivery --revision 1 --ref),"candidate=$_[1]",'--ref',"work=$w->{ref}")}
sub until_event {
    my ($event)=@_;my $deadline=time+50;
    while(time<$deadline) {
        my $r=one(qw(servitor step --policy policy));
        return $r if ($r->{event}//'') eq $event;
        die $r->{detail} if ($r->{event}//'') eq 'blocked';
        sleep 0.03 if $r->{status};
    }
    die "timed out waiting for $event";
}
sub done {until_event('publication_receipt');until_event('transition_receipt')}
start('first',$a);done();
is(git(qw(rev-parse delivered)),$a,'first sibling admitted');
start('second',$b);until_event('publication_conflict');until_event('blocked');
is(git(qw(rev-parse delivered)),$a,'divergent approved sibling cannot replace first');
put('spec','revised rule');one(qw(telos spec publish --id),$spec->{id},qw(--expected 1 --body-file spec));
my $new=work(2);
sub transition {
    my ($seq,$name,$candidate,$work)=@_;
    one(qw(workflow transition apply --id second --expected),$seq,'--operation-id',"external-$seq",'--name',$name,
        '--ref',"candidate=$candidate",'--ref',"work=$work->{ref}");
}
transition(2,'retry_integration',$b,$new);
my $stale=until_event('blocked');
like($stale->{detail},qr/different subject or work revision/,'original evidence cannot admit the revised obligation');
git(qw(switch -q -c combined delivered));
isnt(system('git','merge','--no-edit',$b),0,'conflicting sibling edits need a disposition');
put('rule','first and second');git(qw(add rule));git(qw(commit -qm resolved));
my $combined=git(qw(rev-parse HEAD));git(qw(switch -q main));
transition(3,'retry_integration',$combined,$new);
like(until_event('blocked')->{detail},qr/requires test and review/,'old report cannot approve the replacement subject');
transition(4,'retest',$combined,$new);done();
is(git(qw(rev-parse delivered)),$combined,'combined result admitted after fresh evidence');
my @decisions=rows(qw(servitor decision list --subject),$combined,'--work',$new->{ref});
is(scalar @decisions,3,'combined test, review and integration have distinct records');
my $admission=$decisions[-1];
is($admission->{spec_revision},2,'decision identifies the revised specification');
is_deeply([sort @{$admission->{basis}}],[sort map {$_->{action}} @decisions[0,1]],'admission names the exact test and review operations');
my @old=rows(qw(servitor decision list --subject),$b);
is($old[0]{spec_revision},1,'old evidence retains its original subject and spec');
git('switch','-q','-c','independent',$base);put('sign','new');
git(qw(add sign));git(qw(commit -qm sign));my $other=git(qw(rev-parse HEAD));
git(qw(switch -q main));start('third',$other);until_event('publication_conflict');until_event('blocked');
my @pinned=rows(qw(servitor decision list --subject),$other);
is($pinned[0]{observed_spec_revision},2,'decision distinguishes current spec from its pinned revision');
like($pinned[0]{applicability},qr/pinned Work/,'scope recorded when the spec advances');
git(qw(switch -q -c clean-join delivered));git('merge','--no-edit',$other);
my $clean=git(qw(rev-parse HEAD));git(qw(switch -q main));
is(scalar(rows(qw(servitor decision list --subject),$clean)),0,'a clean merge has no implicit approval');
one(qw(workflow transition apply --id third --expected 2 --operation-id combined-check --name retest --ref),"candidate=$clean");
done();is(git(qw(rev-parse delivered)),$clean,'clean merge admitted with its own test and review');
chdir '/';done_testing();
