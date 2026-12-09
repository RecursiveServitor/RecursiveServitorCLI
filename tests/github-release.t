#!/usr/bin/env perl
use strict;
use warnings;
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use Test::More;
my $dir=tempdir(CLEANUP=>1);
chdir $dir or die $!;
sub out {open my $f,'-|',@_ or die $!;my $s=do{local $/;<$f>}//'';close $f or die "@_";chomp $s;return $s}
sub git {return out('git',@_)}
git(qw(init -q -b main));git(qw(init --bare -q upstream.git));
git(qw(-c user.name=test -c user.email=test@example.org commit -qm base --allow-empty));
my $sha=git(qw(rev-parse HEAD));
git('config','url.'.$dir.'/upstream.git.insteadOf','https://github.com/Test/Fixture.git');
open my $gh,'>','gh' or die $!;
print {$gh} <<'GH';
#!/bin/sh
set -eu
case "$1" in
  api)
    if test -f offline; then exit 1; fi
    if test -f released; then
      echo '{"data":{"repository":{"id":"repo","release":{"isDraft":false,"url":"release-url"}}}}'
    else echo '{"data":{"repository":{"id":"repo","release":null}}}'; fi ;;
  release) touch released ;;
esac
GH
close $gh;chmod 0700,'gh';local $ENV{PATH}="$dir:$ENV{PATH}";
my $adapter="$FindBin::Bin/../effect-providers/github-release";
open my $request,'>','request' or die $!;
print {$request} encode_json({candidate=>$sha,target=>'Test/Fixture@v1'});close $request;
sub invoke {
    return decode_json(out('sh','-c','exec "$1" "$2" < request','sh',$adapter,$_[0]));
}
is(invoke('observe')->{state},'absent','empty destination permits conditional creation');
git('push','-q',"$dir/upstream.git","$sha:refs/heads/main","$sha:refs/tags/v1");
is(invoke('observe')->{state},'absent','partial remote success can resume');
is(invoke('apply')->{release},'release-url','publishes the pinned tag');
is(invoke('observe')->{candidate},$sha,'lost receipt recovered from release and Git objects');
open my $offline,'>','offline' or die $!;close $offline;
is(invoke('observe')->{state},'unknown','unavailable release service leaves outcome unknown');
unlink 'offline';
git(qw(-c user.name=test -c user.email=test@example.org commit -qm another --allow-empty));
my $other=git(qw(rev-parse HEAD));
git('push','-q','--force',"$dir/upstream.git","$other:refs/tags/v1");
is(invoke('observe')->{state},'conflict','destination tag occupied by another revision');
is(git('--git-dir',"$dir/upstream.git",'rev-parse','refs/tags/v1'),$other,'inspection preserved divergent tag');
chdir '/';done_testing();
