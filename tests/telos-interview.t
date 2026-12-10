#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use JSON::PP;
use Test::More;
my $cli = "$FindBin::Bin/../bin/servitor";
my $tmp = tempdir(CLEANUP=>1);
chdir $tmp or die $!;
local $ENV{XDG_STATE_HOME}="$tmp/state";
local $ENV{PATH}="$tmp:$ENV{PATH}";
system(qw(git init -q)) == 0 or die;
sub put { open my $f,'>:raw',$_[0] or die $!; print {$f} $_[1]; close $f or die $! }
sub call {
    open my $fh,'-|',$cli,@_ or die $!;
    my @out = map { decode_json($_) } <$fh>;
    close $fh or die "@_ failed\n";
    return wantarray ? @out : $out[0];
}
sub interview { call('telos','interview',@_) }
sub reach {
    my ($state)=@_;
    for (1..80) {
        my $s=interview('show',qw(--id demo));
        return $s if $s->{state} eq $state;
        die $s->{blocker} if $s->{blocker};
        call(qw(step));
    }
    die "Never reached $state";
}
put('at',"#!/bin/sh\nexec /bin/sh\n");
put('codex',<<'MOCK');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
local $/;
my $input=<STDIN>;
my ($line)=$input =~ /^(\{"contracts".*\})$/m;
my $request=decode_json($line);
my ($path)=map { $ARGV[$_+1] } grep { $ARGV[$_] eq '--output-last-message' } 0..$#ARGV;
die "missing assessment context" unless $request->{initial_refs}{base_body} =~ /Retain audit history/;
my @rounds=@{$request->{history}};
my ($outcome,$refs);
if (!@rounds) { ($outcome,$refs)=('ask',{questions=>'Do pending requests count?'}) }
else {
    die "lost original answer" unless grep { ($_->{refs}{answer}//'') eq 'Include pending' } @rounds;
    my $change=grep { $_->{name} eq 'request-changes' } @rounds;
    ($outcome,$refs)=('propose',{draft=>'Retain audit history. Include pending requests.'.($change ? ' Count once.' : '')});
}
open my $f,'>',$path or die $!;
print {$f} encode_json({result=>{$outcome=>{refs=>$refs,extra_refs=>[]}}});
close $f or die;
MOCK
chmod 0700,'at','codex';
put('original','Retain audit history. Count completed requests.');
my $spec=call(qw(telos spec publish --title Limits --body-file original));
put('brief','Count pending requests too, clarify details.');
my @start=(qw(start --id demo --brief-file brief --spec-id),$spec->{id},qw(--expected 1));
my $s=interview(@start);
is($s->{state},'assessing','start returns immediately');
is_deeply(interview(@start),$s,'start retries by instance id');
my $ask=reach('awaiting_answer');
is($ask->{questions},'Do pending requests count?','pending question exposed');
is_deeply($ask->{actions},['answer'],'only answer is available');
call(qw(step));
is(scalar(()=call(qw(action list --instance demo))),1,'waiting consumes no executor');
put('answer','Include pending');
my @answer=(qw(answer --id demo --operation-id reply --expected),$ask->{sequence},qw(--answer-file answer));
my $receipt=interview(@answer);
my $draft=reach('awaiting_review');
is_deeply(interview(@answer),$receipt,'late retry returns original receipt');
ok(!eval { interview(qw(answer --id demo --operation-id late --expected),$ask->{sequence},qw(--answer-file answer)); 1 },'stale answer rejected');
put('changes','Count each request once.');
interview(qw(request-changes --id demo --operation-id edit --expected),$draft->{sequence},qw(--changes-file changes));
my $next=reach('awaiting_review');
isnt($next->{draft_revision},$draft->{draft_revision},'new draft identity');
ok(!eval {interview(qw(approve --id demo --expected),$next->{sequence},qw(--operation-id wrong --draft-revision),$draft->{draft_revision}); 1},'mismatched approval rejected');
my @approve=(qw(approve --id demo --expected),$next->{sequence},qw(--operation-id approved --draft-revision),$next->{draft_revision});
my $approval=interview(@approve);
my $published=reach('published');
is($published->{spec_ref},"telos:spec:$spec->{id}:2",'published spec revision exposed');
is(call(qw(telos spec show --id),$spec->{id})->{body},$next->{draft},'exact approved text published on original spec');
is_deeply(interview(@approve),$approval,'approval replays after publication');
my $full=interview(qw(show --id demo --history));
is(scalar @{$full->{history}},7,'each round and publication retained');
my $projection=call(qw(telos graph));
my %nodes=map { $_->{key}=>$_ } @{$projection->{nodes}};
is($nodes{'brief:demo'}{state},'completed','publication completes the originating brief');
ok($nodes{'interview:demo'}{historical},'published change folds into history');
is($nodes{"draft:$draft->{sequence}:demo"}{state},'changes_requested','feedback remains attached to its proposal');
my $accepted_key="draft:$next->{sequence}:demo";
is($nodes{$accepted_key}{state},'published','the accepted proposal records publication');
is($nodes{$accepted_key}{spec_ref},$published->{spec_ref},'approved proposal retains the exact published revision');
ok(grep({ $_->{from} eq $accepted_key && $_->{to} eq $published->{spec_ref}
    && $_->{relation} eq 'approved as' } @{$projection->{edges}}),'the graph links the exact approved proposal');
my $prior_draft=call(qw(telos graph --node),"draft:$draft->{sequence}:demo");
is((grep { $_->{sequence} == $draft->{sequence} } @{$prior_draft->{history}})[0]{refs}{draft},
    $draft->{draft},'the existing historical draft key resolves to the original document');
sub manual_draft {
    my ($id,$body,$extra) = @_;
    interview('start','--id',$id,'--brief-file','brief',@$extra);
    put('proposal.json',encode_json({draft=>$body}));
    call(qw(workflow transition apply --id),$id,qw(--expected 0 --operation-id fixture --name propose --refs-file proposal.json));
    my $s=interview('show','--id',$id);
    interview('approve','--id',$id,'--expected',1,'--operation-id','approve','--draft-revision',$s->{draft_revision});
}
my $long = "Unicode \x{e6}\n" x 20000;
manual_draft('new',$long,['--title','New spec']);
my $new;
for (1..30) {
    call(qw(step));
    $new=interview(qw(show --id new));
    last if $new->{state} eq 'published';
}
like($new->{spec_ref},qr/^telos:spec:([^:]+):1$/,'new spec is published once');
my ($new_id)=$new->{spec_ref}=~/^telos:spec:([^:]+):/;
is(call(qw(telos spec show --id),$new_id)->{body},$long,'large Unicode draft survives publication');
manual_draft('stale','Obsolete draft',['--spec-id',$spec->{id},'--expected',1]);
my $stale;
for (1..20) {
    call(qw(step));
    $stale=interview(qw(show --id stale));
    last if $stale->{blocker};
}
like($stale->{blocker},qr/Spec advanced from revision 1 to 2/,'competing spec change reported to interface');
is(call(qw(telos spec show --id),$spec->{id})->{revision},2,'conflicting approval preserves newer spec');
manual_draft('third','Third approved revision',['--spec-id',$spec->{id},'--expected',2]);
my $third;
for (1..30) {
    call(qw(step));
    $third=interview(qw(show --id third));
    last if $third->{state} eq 'published';
}
is($third->{spec_ref},"telos:spec:$spec->{id}:3",'a third change publishes independently');
my %final=map { $_->{key}=>$_ } @{call(qw(telos graph))->{nodes}};
ok($final{$published->{spec_ref}}{historical},'an older revision folds into history');
is($final{$accepted_key}{spec_ref},$published->{spec_ref},'a later head does not rebind historical approval');
is($final{$third->{spec_ref}}{state},'published','the new head remains current');
chdir '/' or die;
done_testing();
