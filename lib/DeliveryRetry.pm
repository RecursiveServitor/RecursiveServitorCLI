package DeliveryRetry;
use strict;
use warnings;
use Actualization ();
use JSON::PP;
use ProjectScope ();
use Runs ();
use StateDB ();
use TelosObligations ();

sub history { return Actualization::call('workflow','transition','history','--id',$_[0]{id}) }

sub plan {
    my ($child,$action,$operation) = @_;
    my $d = $action->{data};
    die "Retry requires the current failed delivery visit\n"
        unless Actualization::is_child($child) && $child->{state} eq 'blocked'
            && $action->{state} eq 'applied' && $child->{sequence} == $action->{sequence}+1
            && ($d->{result}{outcome} // '') eq 'executor_error';
    my ($last) = (history($child))[-1];
    die "The failed attempt no longer owns this visit\n"
        unless $last && $last->{operation_id} eq $action->{id} && $last->{name} eq 'execution_failed'
            && $last->{source} =~ /\A(?:implementing|testing|reviewing)\z/;
    my $work = Actualization::one('telos','work','show','--id',$d->{task});
    die "The original Work revision is no longer open\n" unless $work->{state} eq 'open'
        && ($work->{ref} // '') eq $child->{refs}{work};
    my @instances = Actualization::call('workflow','instance','list');
    my %by_id = map { $_->{id}=>$_ } @instances;
    my $parent = $by_id{$child->{refs}{parent}} or die "Delivery batch is missing\n";
    die "The delivery batch cannot be resumed\n"
        unless Actualization::is_parent($parent) && $parent->{state} =~ /\A(?:blocked|executing)\z/;
    my $refs = Actualization::all_refs($parent);
    my $cfg = Actualization::configuration();
    my $old_single = !$refs->{admission} && !$refs->{delivery_role} && $cfg && !$cfg->{mode}
        && $cfg->{spec_id} eq $refs->{spec_id} && $cfg->{target} eq $refs->{target};
    die "Project no longer authorizes this delivery\n"
        unless $old_single || Actualization::authorized_policy($cfg,$refs);
    my $spec = Actualization::one('telos','spec','show','--id',$refs->{spec_id});
    die "The delivery base or specification changed; retry requires the original scope\n"
        unless ($spec->{revision} // '') eq $refs->{spec_revision}
            && (TelosObligations::head($refs->{target}) // '') eq $refs->{base_commit};
    die "Another delivery is active on this target\n" if grep {
        $_->{id} ne $parent->{id} && Actualization::is_parent($_) && !Actualization::is_terminal($_)
            && $_->{refs}{target} eq $refs->{target}
    } @instances;
    if ($refs->{admission}) {
        my $a = TelosObligations::admission($refs->{spec_id},$refs->{spec_revision});
        die "The original delivery admission is no longer available\n" unless $a
            && $a->{id} eq $refs->{admission} && $a->{state} =~ /\A(?:blocked|queued)\z/
            && !Actualization::rejection_reason($cfg,$a);
    }
    my $manifest = decode_json($refs->{manifest});
    my %items = map { $_->{id}=>$_ } @{$manifest->{items}};
    my ($failed) = grep { $_->{instance} eq $child->{id} } values %items;
    die "Failed work does not belong to the pinned manifest\n" unless $failed;
    my @rows = (restore($child,$last->{source},$last));
    my %affected = ($failed->{id}=>1);
    # The validated manifest is ordered by prerequisite.
    for my $item (@{$manifest->{items}}) {
        next unless grep { $affected{$_} } @{$item->{requires}};
        my $i = $by_id{$item->{instance}} or die "Missing dependent workflow\n";
        if ($i->{state} eq 'awaiting_inputs') {
            $affected{$item->{id}} = 1;
            next;
        }
        next unless $i->{state} eq 'cancelled';
        my ($cancellation) = (history($i))[-1];
        next unless $cancellation->{name} eq 'cancel' && $cancellation->{source} eq 'awaiting_inputs'
            && ($cancellation->{refs}{reason} // '') eq 'A required predecessor did not integrate';
        $affected{$item->{id}} = 1;
        push @rows,restore($i,'awaiting_inputs',$cancellation);
    }
    if ($parent->{state} eq 'blocked') {
        my ($stop) = (history($parent))[-1];
        die "Delivery was blocked outside its dependency reconciliation\n"
            unless $stop->{name} eq 'block' && $stop->{source} eq 'executing'
                && ($stop->{refs}{reason} // '') =~ /\AAt least one Work item did not integrate(?:\z|:)/;
        push @rows,restore($parent,'executing',$stop);
    } elsif ($old_single) {
        my $providers = Actualization::retry_providers($parent) // Actualization::recorded_providers($refs);
        die "Provider changes require a blocked batch before recovery\n"
            if grep { $providers->{$_} ne $cfg->{providers}{$_} } keys %$providers;
    }
    my %plan = (operation=>$operation,rows=>\@rows,admission=>$refs->{admission});
    if ($old_single) {
        $rows[-1]{refs}{retry_providers} = JSON::PP->new->canonical->encode($cfg->{providers})
            if $parent->{state} eq 'blocked';
        my %stage = (implementing=>'implementation',testing=>'testing',reviewing=>'review');
        $plan{provider} = $cfg->{providers}{$stage{$last->{source}}};
    }
    return \%plan;
}

sub restore {
    my ($instance,$state,$prior) = @_;
    return {id=>$instance->{id},sequence=>$instance->{sequence},from=>$instance->{state},to=>$state,
        prior=>$prior->{operation_id},refs=>{}};
}

# Append compensating visits atomically. The operation is also the receipt for
# recovery after the controller restarts between the workflow and action writes.
sub apply {
    my ($plan) = @_;
    my $db = "$Runs::dir/workflow.sqlite3";
    my $project = Runs::quote_sql(ProjectScope::key());
    my $op = Runs::quote_sql($plan->{operation});
    my $sql = '';
    for my $r (@{$plan->{rows}}) {
        my ($id,$from,$to,$prior) = map { TelosObligations::quote($_) } @$r{qw(id from to prior)};
        my $before = $r->{sequence};
        my $after = $before+1;
        my $instance = "project=$project AND id=$id";
        my $history = "project=$project AND instance=$id";
        my $same = "EXISTS (SELECT 1 FROM transitions WHERE $history AND sequence=$after AND operation_id=$op AND name='resume_delivery')";
        my $eligible = "EXISTS (SELECT 1 FROM instances WHERE $instance AND sequence=$before AND state=$from)
            AND EXISTS (SELECT 1 FROM transitions WHERE $history AND sequence=$before AND operation_id=$prior
                         AND source=$to AND destination=$from)
            AND NOT EXISTS (SELECT 1 FROM visit_reservations WHERE $history AND sequence=$before)";
        $sql .= StateDB::guard("delivery_resume", "$same OR ($eligible)");
        # Guards are temporary tables; multiple siblings may have the same sequence.
        $sql .= "DROP TABLE guard_delivery_resume;
            INSERT INTO transitions SELECT $project,$id,$after,$op,'resume_delivery',$from,$to,unixepoch()
            WHERE NOT ($same);
            UPDATE instances SET sequence=$after,state=$to WHERE $instance AND sequence=$before;";
        for my $key (keys %{$r->{refs}}) {
            my ($k,$v) = map { TelosObligations::quote($_) } ($key,$r->{refs}{$key});
            $sql .= "INSERT OR IGNORE INTO transition_refs VALUES($project,$id,$after,$k,$v);";
        }
    }
    StateDB::transaction($db,$sql);
    TelosObligations::reopen_admission($plan->{admission}) if $plan->{admission};
}
1;
