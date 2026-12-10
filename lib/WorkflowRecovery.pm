package WorkflowRecovery;
use strict;
use warnings;
use JSON::PP;

sub uuid {
    return defined($_[0]) && !ref($_[0]) && $_[0] =~ /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/;
}

sub mode {
    my ($state,$d,$blocker) = @_;
    return 'investigating' if $state eq 'recovery_checkpoint';
    return 'investigating' if $state =~ /\Arecovery_(?:queued|running)\z/;
    return 'investigate' if $state eq 'recovery_blocked';
    return 'retry' if $state eq 'failed' || ($blocker && $state eq 'preparation_blocked');
    return 'continue' if $blocker && $state !~ /\A(?:recorded|applied|superseded|recovery_decision)\z/;
    return;
}

sub descriptor {
    my ($action,$current) = @_;
    my ($d,$state) = @$action{qw(data state)};
    my $mode = mode($state,$d,$action->{blocker}) or return;
    return {action=>$action->{id},visit=>0+$action->{sequence},
        attempt=>$d->{retry_token} // $d->{recovery}{id} // $d->{launch_id} // $action->{id},
        available=>($current && !$d->{archive} && $mode ne 'investigating') ? JSON::PP::true : JSON::PP::false,
        reason=>!$current ? 'This workflow visit has ended.'
            : $mode eq 'investigating' ? 'Servitor is investigating the previous attempt.'
            : $action->{blocker}};
}

sub contract {
    return {completed=>[qw(report result)],retry=>['report'],
        resume=>[qw(report checkpoint)],decision=>[qw(report question)],unknown=>['report']};
}

1;
