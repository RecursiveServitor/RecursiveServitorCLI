#!/usr/bin/env perl
use strict;
use warnings;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use JSON::PP;
use POSIX qw(_exit);
use Test::More;
use Time::HiRes qw(sleep time);

my $cli = "$FindBin::Bin/../bin/servitor";
my $root = tempdir(CLEANUP => 1);
my $sqlite = (grep { -x $_ } map { "$_/sqlite3" } split /:/, $ENV{PATH})[0] // die "sqlite3 missing\n";
mkdir "$root/bin" or die $!;
copy("$FindBin::Bin/servitor-test-sqlite","$root/bin/sqlite3") or die $!;
chmod 0700, "$root/bin/sqlite3" or die $!;
local $ENV{PATH} = "$root/bin:$ENV{PATH}";
local $ENV{SERVITOR_TEST_SQLITE} = $sqlite;

sub put {
    my ($path,$body) = @_;
    open my $fh,'>:raw',$path or die "$path: $!";
    print {$fh} $body or die $!;
    close $fh or die $!;
}
sub lines {
    my ($path) = @_;
    return () unless -f $path;
    open my $fh,'<',$path or die $!;
    chomp(my @lines = <$fh>);
    return @lines;
}
sub invoke {
    my (@args) = @_;
    my $pid = open my $fh, '-|';
    die "fork: $!" unless defined $pid;
    unless ($pid) {
        open STDERR, '>>', "$ENV{SERVITOR_FIXTURE}/cli.log" or _exit(1);
        exec $cli, @args or _exit(1);
    }
    my @out = <$fh>;
    close $fh;
    return ($?, [map { decode_json($_) } @out]);
}
sub call {
    my ($status,$rows) = invoke(@_);
    die "@_ failed: " . join("\n",lines("$ENV{SERVITOR_FIXTURE}/cli.log")) . "\n" if $status;
    return $rows;
}
sub step { return call('step','--policy',"$ENV{SERVITOR_FIXTURE}/policy")->[0]; }
sub info { return call('workflow','instance','show','--id','task')->[0]; }
sub spin {
    my ($limit,$until) = @_;
    for (1..$limit) {
        my $step = step();
        return 1 if $until->($step);
        sleep .03;
    }
    return;
}

my $executor = "$root/execute";
put($executor, <<'EXECUTOR');
#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
use Time::HiRes qw(sleep time);
local $/;
my $request = decode_json(<STDIN>);
my $dir = $ENV{SERVITOR_FIXTURE};
my $seq = $request->{sequence};
open my $entries,'>>',"$dir/entries" or die $!;
print {$entries} "$request->{launch_id} $seq\n";
close $entries or die $!;
open my $gate,'>',"$dir/entered-$seq" or die $!;
print {$gate} getppid(), "\n";
close $gate or die $!;
my $deadline = time + 20;
sleep .02 while -f "$dir/hold-$seq" && time < $deadline;
die "test gate timed out\n" if -f "$dir/hold-$seq";
print encode_json({outcome=>$seq < 2 ? 'again' : 'finish',refs=>{result=>"visit:$seq"}}),"\n";
EXECUTOR
chmod 0700, $executor or die $!;

my $serial = 0;
sub fixture {
    my ($test) = @_;
    my $dir = "$root/trial-" . ++$serial;
    mkdir $dir or die $!;
    chdir $dir or die $!;
    local $ENV{XDG_STATE_HOME} = "$dir/state";
    local $ENV{SERVITOR_FIXTURE} = $dir;
    make_path('.servitor/providers');
    put('.servitor/workflows.json',encode_json({version=>1,recovery=>{provider=>'fixture-recovery'}}));
    put('.servitor/providers/fixture-recovery',<<'RECOVERY');
#!/bin/sh
cat >/dev/null
printf '%s\n' '{"outcome":"unknown","refs":{"report":"The runner left no receipt."}}' > "$SERVITOR_RESULT_FILE"
RECOVERY
    chmod 0700,'.servitor/providers/fixture-recovery' or die $!;
    put("$dir/definition",encode_json({
        initial=>'working',states=>[qw(working done)],terminal=>['done'],
        transitions=>[
            {name=>'again',from=>'working',to=>'working',requires=>['result']},
            {name=>'finish',from=>'working',to=>'done',requires=>['result']},
        ],
    }));
    put("$dir/policy",encode_json({definition=>'flow',states=>{
        working=>{executor=>$executor,outcomes=>{again=>'again',finish=>'finish'}},
    }}));
    call('workflow','definition','publish','--id','flow','--expected',0,'--file',"$dir/definition");
    call('workflow','instance','start','--definition','flow','--revision',1,'--id','task');
    my @result = $test->($dir);
    chdir $root or die $!;
    return @result;
}

sub fault_step {
    my ($event,$ready) = @_;
    local $ENV{SERVITOR_TEST_CUT} = $event;
    local $ENV{SERVITOR_TEST_CUT_READY} = $ready;
    local $ENV{SERVITOR_TEST_CUT_MARKER} = "$ENV{SERVITOR_FIXTURE}/cut";
    unlink $ENV{SERVITOR_TEST_CUT_MARKER};
    my ($status,$rows) = invoke('step','--policy',"$ENV{SERVITOR_FIXTURE}/policy");
    if ($status) {
        die "Unexpected step failure for $event (status $status)\n" unless ($status & 127) == 9
            && ((lines($ENV{SERVITOR_TEST_CUT_MARKER}))[0] // '') eq $event;
        return 1;
    }
    return 0;
}

sub run_to_cut {
    my ($event,$ready) = @_;
    for (1..30) {
        return 1 if fault_step($event,$ready);
        sleep .03;
    }
    return;
}

subtest 'controller killed while detached executor is active' => sub {
    fixture(sub {
        my ($dir) = @_;
        put("$dir/hold-0",'');
        ok(run_to_cut('submission_receipt'), 'SIGKILL after queue submission');
        my $queued = call('queue','list')->[0];
        ok($queued, 'queue item committed before its controller receipt');
        ok(run_to_cut('launch_dispatched',"$dir/entered-0"),'SIGKILL before the launch receipt');
        my $action = call('action','list')->[0];
        is($action->{state},'launch_requested','launch receipt did not commit');
        is(step()->{event},'launch_receipt','fresh controller sees the existing process');
        unlink "$dir/hold-0" or die $!;
        ok(run_to_cut('transition_receipt'), 'SIGKILL after applying the workflow transition');
        is(info()->{sequence},1,'workflow visit committed before the receipt');
        is(step()->{event},'transition_receipt','fresh controller recovers transition receipt');
        is(call('queue','list')->[0]{id},$queued->{id},'replayed submission kept the original item');
        ok(spin(65,sub { info()->{state} eq 'done' }),'delivery makes progress after restart');
        my @started = grep { / 0\z/ } lines("$dir/entries");
        is(scalar @started,1,'original visit entered the executor once');
    });
};

subtest 'runner disappears before a durable result' => sub {
    fixture(sub {
        my ($dir) = @_;
        put("$dir/hold-0",'');
        ok(spin(30,sub { -f "$dir/entered-0" }),'executor reached the start gate');
        my ($runner) = lines("$dir/entered-0");
        ok($runner && kill('KILL',-$runner),'killed detached runner and executor process group');
        ok(spin(30,sub { call('status')->[0]{actions}[0]{blocker} }),
            'next step records the missing result as a blocker');
        like(call('status')->[0]{actions}[0]{blocker},qr/without a durable result/,
            'lost run is visible as ambiguous');
        is(info()->{sequence},0,'workflow stays on the unresolved visit');
        is(scalar(lines("$dir/entries")),1,'controller does not replay a possibly executed launch');
    });
};

subtest 'completed result from a superseded visit stays historical' => sub {
    fixture(sub {
        my ($dir) = @_;
        put("$dir/hold-0",'');
        ok(spin(30,sub { -f "$dir/entered-0" }),'first visit launched');
        my $old = call('action','list')->[0]{id};
        call('workflow','transition','apply','--id','task','--expected',0,
            '--operation-id','operator','--name','again','--ref','result=visit:0');
        ok(spin(30,sub { call('action','show',$old)->[0]{state} eq 'superseded' }),
            'operator transition supersedes the earlier running visit');
        unlink "$dir/hold-0" or die $!;
        ok(spin(85,sub { info()->{state} eq 'done' }),'later visit makes progress');
        my @first = grep { $_->{expected} == 0 } @{history()};
        is_deeply([map { $_->{operation_id} } @first],['operator'],'late result never gains a second transition');
        is(call('action','show',$old)->[0]{data}{result}{refs}{result},'visit:0',
            'late output is still inspectable');
    });
};

sub history { return call('workflow','transition','history','--id','task'); }

# Model only external identities and visit ordering. Controller phases are not model states.
sub property {
    my (@trace) = @_;
    my $error;
    eval {
        fixture(sub {
            my ($dir) = @_;
            my (%queue_ids,%published,%entries);
            my $observed = 0;
            my $check = sub {
                my ($check_queue) = @_;
                my $h = history();
                die "history regressed\n" if @$h < $observed;
                $observed = @$h;
                my %ops;
                for my $i (0..$#$h) {
                    my $row = $h->[$i];
                    die "stale or duplicate transition\n" unless $row->{expected} == $i
                        && $row->{sequence} == $i+1 && !$ops{$row->{operation_id}}++;
                    my $canonical = encode_json([$row->{name},$row->{refs}{result}]);
                    $published{$i} //= $canonical;
                    die "transition changed after publication\n" if $published{$i} ne $canonical;
                    die "wrong executor result applied\n" if $row->{refs}{result} ne "visit:$i";
                }
                my (%keys,%refs);
                for my $item ($check_queue ? @{call('queue','list')} : ()) {
                    my $key = $item->{submission_key};
                    die "duplicate or unkeyed queue item\n" if !defined($key) || $keys{$key}++;
                    die "duplicate queue submission for the action\n" if $refs{$item->{ref}}++;
                    $queue_ids{$key} //= $item->{id};
                    die "queue identity changed\n" if $queue_ids{$key} ne $item->{id};
                }
                my %visits;
                for my $entry (lines("$dir/entries")) {
                    my ($id,$seq) = split / /,$entry;
                    die "executor entered twice for a visit\n" if $visits{$seq}++;
                    $entries{$seq} //= $id;
                    die "launch identity changed\n" if $entries{$seq} ne $id;
                }
            };
            for my $operation (@trace) {
                if ($operation eq 'pause' || $operation eq 'resume') {
                    call($operation);
                } elsif ($operation eq 'stale') {
                    my $seq = info()->{sequence};
                    if ($seq) {
                        my ($status) = invoke('workflow','transition','apply','--id','task','--expected',0,
                            '--operation-id','delayed','--name','again','--ref','result=visit:0');
                        die "late observation advanced a newer visit\n" unless $status;
                    }
                } elsif ($operation eq 'replay') {
                    if (my $previous = history()->[0]) {
                        my $copy = call('workflow','transition','apply','--id','task','--expected',$previous->{expected},
                            '--operation-id',$previous->{operation_id},'--name',$previous->{name},
                            '--ref',"result=$previous->{refs}{result}")->[0];
                        die "replay receipt changed\n" if JSON::PP->new->canonical->encode($copy) ne JSON::PP->new->canonical->encode($previous);
                    }
                } elsif ($operation =~ /^cut:(.+)$/) {
                    fault_step($1,undef);
                } else {
                    step();
                }
                $check->($operation eq 'cut:submission_receipt') unless $operation eq 'pause' || $operation eq 'resume';
            }
            call('resume');
            die "delivery failed to converge\n" unless info()->{state} eq 'done'
                || spin(85,sub { ($_[0]{event} // '') eq 'transition_receipt' && info()->{state} eq 'done' });
            $check->(1);
            die "instance and history disagree\n" if info()->{sequence} != $observed;
            die "delivery skipped a visit\n" unless $observed == 3 && keys(%entries) == 3;
        });
        1;
    } or $error = $@ || "unknown property failure\n";
    chdir $root or die $!;
    return $error;
}

my @choices = (
    ('step') x 5, qw(pause resume stale replay),
    map { "cut:$_" } qw(submission_receipt launch_dispatched transition_receipt),
);
my @seeds = defined $ENV{SERVITOR_TEST_SEED} ? ($ENV{SERVITOR_TEST_SEED}) : (7,29,101,239,1009,1987);
for my $seed (@seeds) {
    die "Invalid seed\n" unless $seed =~ /\A[1-9][0-9]{0,8}\z/;
    my $rng = $seed;
    my @trace;
    for (1..24) {
        $rng = ($rng * 48271) % 2147483647;
        push @trace, $choices[$rng % @choices];
    }
    my $failure = property(@trace);
    ok(!$failure,"recovery properties and convergence (seed $seed)");
    if ($failure) {
        # Bounded shrinking. Preserve the observed failure message as well as a reproducing trace.
        my $signature = (split /\n/,$failure)[0];
        my $attempts = 0;
        for (my $i = $#trace; $i >= 0 && $attempts++ < 8; $i--) {
            my @shorter = @trace;
            splice @shorter,$i,1;
            my $again = property(@shorter);
            @trace = @shorter if $again && (split /\n/,$again)[0] eq $signature;
        }
        diag($failure, "Replay: SERVITOR_TEST_SEED=$seed prove tests/servitor-recovery.t\n",
            'Reduced trace: ', join(' ',@trace));
    }
}

chdir '/' or die $!;
done_testing();
