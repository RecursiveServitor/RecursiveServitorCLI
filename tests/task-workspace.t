#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Temp qw(tempdir);
use Cwd qw(abs_path);
use Test::More;
use TaskWorkspace;

my $tmp=tempdir(CLEANUP=>1);
local $ENV{XDG_STATE_HOME}="$tmp/state";
my $provider=abs_path("$FindBin::Bin/../workspace-providers/git");
sub git { open my $f,'-|','git',@_ or die $!; local $/; my $s=<$f>//''; close $f or die "git @_"; $s =~ s/\n\z//; return $s }
sub put {open my $f,'>',$_[0] or die $!; print {$f} $_[1]; close $f or die $!}
sub contents {open my $f,'<',$_[0] or die $!;local $/;return <$f>}
git('init','-q','--bare',"$tmp/remote");
git('init','-q',"$tmp/a");
git('-C',"$tmp/a",'-c','user.name=test','-c','user.email=test@localhost','commit','-qm','base','--allow-empty');
my $base=git('-C',"$tmp/a",'rev-parse','HEAD');
git('-C',"$tmp/a",'remote','add','origin',"$tmp/remote");
git('-C',"$tmp/a",'push','-q','origin','HEAD');
git('clone','-q',"$tmp/remote","$tmp/b");
sub invoke {
    my ($host,$op,$task,%args)=@_;
    return TaskWorkspace::invoke({provider=>$provider,project_dir=>"$tmp/$host"},$op,
        {task=>$task,source=>$base,remote=>'origin',%args});
}
git('-C',"$tmp/a",'remote','set-url','origin',"$tmp/offline");
my $one=invoke('a','open','one')->{cwd};
ok(-d $one,'remote-backed task can start offline before its first handoff');
git('-C',"$tmp/a",'remote','set-url','origin',"$tmp/remote");
my $two=invoke('a','open','two')->{cwd};
isnt($one,$two,'distinct tasks get distinct directories');
put("$one/new-file","unfinished\n");
is(invoke('a','open','one')->{cwd},$one,'reassignment reopens the existing worktree');
my $rev=invoke('a','checkpoint','one')->{revision};
is(invoke('a','checkpoint','one')->{revision},$rev,'checkpoint replay returns the same commit');
my $receiver=invoke('b','open','one',revision=>$rev)->{cwd};
is(contents("$receiver/new-file"),"unfinished\n",'an independent clone receives uncommitted new source');
put("$receiver/new-file","rework\n");
my $next=invoke('b','checkpoint','one')->{revision};
invoke('a','open','one',revision=>$next);
is(contents("$one/new-file"),"rework\n",'a returning host opens the exact acknowledged revision');
put("$one/new-file","last edit\n");
git('-C',"$tmp/a",'remote','set-url','origin',"$tmp/offline");
ok(!eval {invoke('a','checkpoint','one');1},'unavailable remote blocks handoff');
is(contents("$one/new-file"),"last edit\n",'failed sync preserves local edits');
git('-C',"$tmp/a",'remote','set-url','origin',"$tmp/remote");
my $final=invoke('a','checkpoint','one')->{revision};
my ($ref)=git('-C',"$tmp/a",'ls-remote','--heads','origin','refs/heads/rscli/tasks/*') =~ /\t(\S+)/;
git('--git-dir',"$tmp/remote",'update-ref',$ref,$base,$final);
ok(!eval {invoke('a','checkpoint','one');1},'divergent remote branch blocks replay');
is(git('--git-dir',"$tmp/remote",'rev-parse',$ref),$base,'divergent remote branch is preserved');
git('--git-dir',"$tmp/remote",'update-ref',$ref,$final,$base);
invoke('a','checkpoint','one');
ok(!eval {invoke('a','remove','one');1},'unpublished working tree is preserved');
git('-C',"$tmp/a",'branch','accepted',$final);
git('-C',"$tmp/a",'remote','set-url','origin',"$tmp/offline");
ok(!eval {invoke('a','remove','one');1},'offline remote leaves cleanup pending');
ok(!-e $one,'local cleanup finishes independently');
git('-C',"$tmp/a",'remote','set-url','origin',"$tmp/remote");
git('--git-dir',"$tmp/remote",'update-ref',$ref,$base,$final);
ok(!eval {invoke('a','remove','one');1},'cleanup preserves a divergent remote branch');
git('--git-dir',"$tmp/remote",'update-ref',$ref,$final,$base);
is(invoke('a','remove','one')->{state},'removed','cleanup retry retires the owned remote ref');
ok(!-d $one && -d $two,'only the completed task checkout is removed');
is(git('--git-dir',"$tmp/remote",'for-each-ref','--format=%(refname)',$ref),'','remote task ref removed');
is(invoke('a','remove','one')->{state},'removed','cleanup replays');
ok(!eval {invoke('a','open','one');1},'retired acquisition remains closed');
chdir '/'; done_testing();
