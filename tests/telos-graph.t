#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use Cwd qw(getcwd);
use JSON::PP;
use Test::More;
my $cli="$FindBin::Bin/../bin/servitor";
my $root=tempdir(CLEANUP=>1);
local $ENV{XDG_STATE_HOME}="$root/state";
mkdir "$root/A"; mkdir "$root/B"; chdir "$root/A" or die $!;
sub row {
    open my $fh,'-|',$cli,@_ or die $!;
    my $value=decode_json(scalar <$fh>); close $fh or die "@_ failed"; return $value;
}
sub graph { row('telos','graph',@_) }
my $empty=graph();
is_deeply($empty->{nodes},[],'empty canvas');
ok(!-e "$root/state",'opening graph creates no storage');
open my $text,'>','body' or die $!;print {$text} "Rules\n";close $text;
my $spec=row(qw(telos spec publish --title Lending --body-file body));
my $work=row(qw(telos work create --spec-id),$spec->{id},qw(--spec-revision 1 --instructions-file body --criteria-file body));
row(qw(telos execution create --id attempt --ref),$work->{ref});
row(qw(telos evidence add --id report --execution-id attempt --kind test --ref report-ref));
row(qw(telos work accept --id),$work->{id},qw(--expected 1 --evidence report --rationale-file body));
my $g=graph();
my %edges=map {join(' ',@{$_}{qw(from relation to)})=>1} @{$g->{edges}};
ok($edges{"telos:spec:$spec->{id}:1 derived work $work->{ref}"},'work anchored to pinned spec revision');
ok($edges{"evidence:report supports acceptance $work->{ref}"},'acceptance cites actual evidence');
is(graph('--node',$work->{ref})->{acceptance}{rationale},"Rules\n",'detail resolves acceptance');
is(graph('--node','evidence:report')->{ref},'report-ref','evidence detail resolves reference');
chdir "$root/B" or die $!;
my $other=graph();
isnt($other->{project},$g->{project},'storage keys separate projects');
is_deeply($other->{nodes},[],'no cross-project graph nodes');
system($cli,'telos','graph','--node',$work->{ref});
is($? >> 8,44,'cross-project detail lookup is missing');
chdir '/' or die;
done_testing();
