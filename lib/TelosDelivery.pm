package TelosDelivery;
use strict;
use warnings;
use TelosInterview ();

our $definition = 'telos-implementation';
our $revision = 1;

sub install {
    TelosInterview::install_definition($definition,$revision,
        "$TelosInterview::root/workflows/telos-implementation-v1.json");
}

sub operation_id {
    my ($instance) = @_;
    $instance =~ /\Aimplementation-([0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12})\z/
        or die "Invalid implementation instance ID\n";
    return $1;
}

sub target {
    my ($instance) = @_;
    return 'refs/heads/servitor/implementation/' . operation_id($instance);
}

sub policy {
    my ($instance) = @_;
    return unless $instance->{definition} eq $definition && $instance->{revision} == $revision;
    return {
        definition=>$definition,
        states=>{
            defining_work=>{
                executor=>"$TelosInterview::root/lib/telos-prepare-implementation",
                outcomes=>{ok=>'pin_work'},
            },
            implementing=>{
                provider=>'codex', tags=>['worker'],
                prompt=>'Implement the pinned Work and spec in this task workspace. Apply prior test reports or review findings from refs. Add appropriate tests. Leave the changes in the workspace so Servitor can checkpoint the candidate.',
                outcomes=>{ok=>'submit_candidate',executor_error=>'execution_failed'},
            },
            testing=>{
                provider=>'codex', tags=>['tester'],
                prompt=>'Verify the exact candidate in refs.candidate against the pinned Work criteria and the repository test suite. Do not edit the candidate. Report the commands run and their results. Use failed when verification fails or cannot be completed.',
                outcomes=>{ok=>'tests_passed',failed=>'tests_failed',executor_error=>'execution_failed'},
            },
            reviewing=>{
                provider=>'codex', tags=>['reviewer'],
                prompt=>'Independently review the exact candidate in refs.candidate against the pinned Work and spec, using refs.report as test evidence. Do not edit the candidate. Approve only if the evidence supports the criteria and the changes are ready to integrate. Otherwise give actionable findings.',
                outcomes=>{ok=>'approve',rejected=>'request_changes',executor_error=>'execution_failed'},
            },
            integrating=>{
                publish_ref=>target($instance->{id}),
                outcomes=>{integrated=>'record_integration'},
            },
        },
    };
}
1;
