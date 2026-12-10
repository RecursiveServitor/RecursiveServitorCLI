package Actualization;
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use Encode qw(encode_utf8);
use File::Temp;
use JSON::PP;
use ProjectScope;
use Runs;
use ServitorRunner;
use TelosDelivery;
use TelosInterview ();
use TelosObligations qw();

our $parent = 'telos-actualization';
our $child = 'telos-planned-work';
my $json = JSON::PP->new->canonical->utf8;
my $root = $TelosInterview::root;
sub call { TelosInterview::rows(@_) }
sub one { my ($result) = call(@_); return $result }
sub identifier {
    my $value = TelosObligations::digest([ProjectScope::key(),@_]);
    return join '-',substr($value,0,8),substr($value,8,4),substr($value,12,4),substr($value,16,4),substr($value,20,12);
}
sub read_json { $json->decode(utf8::is_utf8($_[0]) ? encode_utf8($_[0]) : $_[0]) }
sub refs_json { my $copy=$json->encode($_[0]); return Encode::decode_utf8($copy) }
sub parse_ref {
    my ($branch) = @_;
    return defined($branch) && !ref($branch) && $branch =~ m{\Arefs/heads/[a-zA-Z0-9][a-zA-Z0-9_./-]*\z}
        && $branch !~ m{\Arefs/heads/servitor/};
}
sub configuration {
    my $path = Runs::project() . '/.servitor/actualization.json';
    return unless -e $path;
    my $cfg = ServitorRunner::read_record($path);
    die "Actualization requires a Git Project\n" unless ProjectScope::key() =~ /\Agit:/;
    die "Invalid actualization configuration\n" unless ref($cfg) eq 'HASH'
        && TelosObligations::token($cfg->{spec_id}) && parse_ref($cfg->{target})
        && TelosObligations::token($cfg->{provider}) && -x "$root/providers/$cfg->{provider}";
    $cfg->{parallel} //= 2;
    die "Invalid actualization parallel limit\n" unless $cfg->{parallel} =~ /\A[1-9][0-9]?\z/;
    return $cfg;
}
sub authorized {
    my ($refs) = @_;
    my $cfg = configuration();
    return unless $cfg && $cfg->{spec_id} eq $refs->{spec_id} && $cfg->{target} eq $refs->{target}
        && $cfg->{provider} eq $refs->{provider};
    return 1 unless $refs->{parent};
    my $parent = one('workflow','instance','show','--id',$refs->{parent});
    return $parent->{state} eq 'executing';
}
sub git {
    my (@args) = @_;
    open my $fh,'-|','git',@args or die "git: $!";
    local $/;
    my $out = <$fh> // '';
    return unless close $fh;
    $out =~ s/\n\z//;
    return $out;
}
sub merge {
    my ($left,$right) = @_;
    return $left if $left eq $right || defined git('merge-base','--is-ancestor',$right,$left);
    return $right if defined git('merge-base','--is-ancestor',$left,$right);
    my $tree = git('merge-tree','--write-tree',$left,$right);
    die "Candidates conflict at their integration boundary\n" unless TelosObligations::object_id($tree);
    return git('commit-tree',$tree,'-p',$left,'-p',$right,'-m','Combine actualization candidates')
        // die "Cannot record the integration candidate\n";
}
sub merge_into {
    my ($ref,$base,@tips) = @_;
    my $existing = TelosObligations::head($ref);
    return $existing if defined $existing;
    my $combined = $base;
    $combined = merge($combined,$_) for @tips;
    git('update-ref','--no-deref',$ref,$combined,'') // die "Cannot retain $ref\n";
    return $combined;
}
sub start {
    my ($id,$definition,$refs) = @_;
    my $file = TelosInterview::refs_file($refs);
    return one('workflow','instance','start','--id',$id,'--definition',$definition,'--revision',1,
        '--refs-file',$file->filename);
}
sub transition {
    my ($i,$edge,$refs) = @_;
    my $file = TelosInterview::refs_file($refs);
    one('workflow','transition','apply','--id',$i->{id},'--expected',$i->{sequence},
        '--operation-id',identifier($i->{id},$i->{sequence},$edge),'--name',$edge,'--refs-file',$file->filename);
    return {instance=>$i->{id},event=>$edge};
}
sub all_refs {
    my ($i) = @_;
    my %refs=%{$i->{refs}};
    for my $edge (call('workflow','transition','history','--id',$i->{id})) {
        @refs{keys %{$edge->{refs}}} = values %{$edge->{refs}};
    }
    return \%refs;
}
sub work {
    my ($refs,$id,$instructions,$criteria) = @_;
    my ($instruction_file,$criteria_file) = (File::Temp->new,File::Temp->new);
    print {$instruction_file} encode_utf8($instructions) or die $!;
    print {$criteria_file} encode_utf8($criteria) or die $!;
    $instruction_file->flush or die $!;
    $criteria_file->flush or die $!;
    return one('telos','work','create','--id',$id,'--spec-id',$refs->{spec_id},'--spec-revision',$refs->{spec_revision},
        '--instructions-file',$instruction_file->filename,'--criteria-file',$criteria_file->filename)->{ref};
}

sub policy {
    my ($i) = @_;
    my $definition = $i->{definition};
    return unless $i->{revision} == 1 && ($definition eq $parent || $definition eq $child);
    my $r = $i->{refs};
    die "Invalid recorded actualization target or provider\n" unless TelosObligations::token($r->{provider})
        && -x "$root/providers/$r->{provider}";
    my $legacy = { %$i, definition=>$TelosDelivery::definition,
        id=>$definition eq $child ? $i->{id} : 'implementation-' . identifier($i->{id},'combined-policy') };
    my $config = TelosDelivery::policy($legacy);
    $config->{definition} = $definition;
    delete $config->{states}{defining_work};
    for my $state (qw(implementing testing reviewing)) {
        $config->{states}{$state}{provider} = $r->{provider};
    }
    if ($definition eq $child) {
        if ($r->{mode} eq 'verify') {
            $config->{states}{testing}{outcomes}{failed}='verification_failed';
            $config->{states}{reviewing}{outcomes}{rejected}='verification_rejected';
        }
        return $config;
    }
    die "Invalid recorded delivery target\n" unless parse_ref($r->{target});
    delete $config->{states}{implementing};
    $config->{states}{integrating}{publish_ref}=$r->{target};
    $config->{states}{testing}{prompt}.=' Validate the combined candidate against all criteria carried in this Work.';
    $config->{states}{planning} = {provider=>$r->{provider},tags=>['prioritizer'],outcomes=>{ok=>'propose',executor_error=>'execution_failed'},
        prompt=>q{Produce refs.plan as a JSON-encoded object with version 1, items and dispositions arrays. Inspect the tracked source at refs.base_commit and the admitted specification at refs.spec. refs.gaps holds the scoped obligation snapshot; refs.active_work holds existing Work. Every new item has id, mode (implement or verify), instructions, criteria, priority (integer, higher first), obligations, requires (other item IDs), and resources (exclusive names) arrays. Decompose only truly independent outcomes. Use a verify item when a gap lacks enough evidence to warrant implementation. For each gap not covered by an item, emit a disposition with obligation, kind (covered, blocked, or no_change), reason, and work for covered. Do not edit the checkout or start executors.}};
    return $config;
}

sub manifest {
    my ($i,$r,$work) = @_;
    my $plan = read_json($r->{plan});
    die "Expected planning result version 1\n" unless ref($plan) eq 'HASH' && defined($plan->{version})
        && $plan->{version} eq '1' && ref($plan->{items}) eq 'ARRAY'
        && ref($plan->{dispositions}) eq 'ARRAY' && @{$plan->{items}} <= 32;
    my %gap = map { $_->{obligation}=>$_ } @{read_json($r->{gaps})};
    my (%items,%covered);
    for my $p (@{$plan->{items}}) {
        die "Invalid plan item\n" unless ref($p) eq 'HASH' && TelosObligations::token($p->{id})
            && !$items{$p->{id}} && ($p->{mode} // '') =~ /\A(?:implement|verify)\z/
            && TelosObligations::text($p->{instructions}) && TelosObligations::text($p->{criteria})
            && defined($p->{priority}) && $p->{priority} =~ /\A-?[0-9]{1,6}\z/
            && ref($p->{obligations}) eq 'ARRAY' && @{$p->{obligations}}
            && !grep { !TelosObligations::token($_) || !$gap{$_} } @{$p->{obligations}};
        for my $field (qw(requires resources)) {
            my %seen;
            die "Invalid $field list\n" unless ref($p->{$field}) eq 'ARRAY'
                && !grep { !TelosObligations::token($_) || $seen{$_}++ } @{$p->{$field}};
        }
        $items{$p->{id}} = {%$p, work_id=>identifier($i->{id},$p->{id},'work'),
            instance=>'implementation-' . identifier($i->{id},$p->{id},'instance')};
        $covered{$_}=1 for @{$p->{obligations}};
    }
    for my $d (@{$plan->{dispositions}}) {
        die "Invalid planning disposition\n" unless ref($d) eq 'HASH' && TelosObligations::token($d->{obligation})
            && $gap{$d->{obligation}} && !$covered{$d->{obligation}} && TelosObligations::text($d->{reason})
            && ($d->{kind} // '') =~ /\A(?:covered|blocked|no_change)\z/;
        if ($d->{kind} eq 'covered') {
            my $ref = $d->{work} // '';
            die "Coverage must refer to existing open Work for this spec revision\n"
                unless grep { $_->{ref} eq $ref && $_->{state} eq 'open' && $_->{spec_revision} == $r->{spec_revision} } @$work;
        }
        $covered{$d->{obligation}}=1;
    }
    die "Planning result omitted an obligation\n" if grep { !$covered{$_} } keys %gap;
    my (@order,%seen);
    while (@order < keys %items) {
        my @ready = sort { $b->{priority}<=>$a->{priority} || $a->{id} cmp $b->{id} }
            grep { !$seen{$_->{id}} && !grep { !$seen{$_} } @{$_->{requires}} } values %items;
        die "Unknown or cyclic dependency in plan\n" unless @ready;
        push @order,@ready;
        $seen{$_->{id}}=1 for @ready;
    }
    return {items=>\@order,dispositions=>$plan->{dispositions}};
}

sub is_terminal {
    my ($i) = @_;
    return $i->{state} =~ /\A(?:done|observed|blocked|rejected|cancelled)\z/;
}

sub snapshot_gaps {
    my ($cfg,$spec,$source) = @_;
    return [grep { $_->{status} ne 'satisfied' }
        @{TelosObligations::projection($cfg->{spec_id},$spec->{revision},$source)}];
}

sub reconcile {
    my ($cfg,$instances) = @_;
    return unless $cfg;
    my %instance = map { $_->{id} => $_ } @$instances;
    my @parents = grep { $_->{definition} eq $parent && $_->{refs}{spec_id} eq $cfg->{spec_id}
        && $_->{refs}{target} eq $cfg->{target} } @$instances;
    for my $i (@$instances) {
        next unless $i->{definition} eq $child && !is_terminal($i);
        my $owner = $instance{$i->{refs}{parent}};
        return transition($i,'cancel',{reason=>'Owning actualization request was cancelled'})
            if $owner && $owner->{state} eq 'cancelled';
    }
    my $target = TelosObligations::git_commit($cfg->{target});
    my $spec = one('telos','spec','show','--id',$cfg->{spec_id});
    my $gaps = snapshot_gaps($cfg,$spec,$target);
    my %final_work = map { $_->{refs}{work} => 1 }
        grep { $_->{definition} eq $child && is_terminal($_) } @$instances;
    my @work = grep { !$final_work{$_->{ref}} } call('telos','work','list','--spec-id',$cfg->{spec_id},'--state','open');

    for my $i (@parents) {
        next unless $i->{state} eq 'done';
        my $r = all_refs($i);
        next unless ($r->{integrated_commit} // '') eq $target;
        my $m = read_json($r->{manifest});
        my %implemented = map { $_=>1 } map { @{$_->{obligations}} } @{$m->{items}};
        my %satisfied = map { $_->{obligation}=>$_ } grep { $_->{status} eq 'satisfied' }
            @{TelosObligations::projection($r->{spec_id},$r->{spec_revision},$target)};
        my $old = read_json($r->{gaps});
        for my $o (@$old) {
            next unless $implemented{$o->{obligation}} && !$satisfied{$o->{obligation}};
            my $op = identifier($i->{id},$o->{obligation},'assessment');
            next if TelosObligations::has_assessment($op);
            TelosObligations::assess($o,$target,'satisfied',"workflow:$i->{id}:$i->{sequence}",$op);
            return {instance=>$i->{id},event=>'obligation_assessed',obligation=>$o->{obligation}};
        }
    }

    for my $i (@parents) {
        my $state = $i->{state};
        next unless $state eq 'admitting' || $state eq 'materializing' || $state eq 'executing';
        my $r = all_refs($i);
        if ($state eq 'admitting') {
            my $same = $target eq $r->{base_commit} && $spec->{revision} == $r->{spec_revision}
                && TelosObligations::digest($gaps) eq TelosObligations::digest(read_json($r->{gaps}));
            return transition($i,'reject',{reason=>'Spec, target, or gap evidence changed during planning'}) unless $same;
            my $m = eval { manifest($i,$r,\@work) };
            return transition($i,'reject',{reason=>$@ || 'Plan was invalid'}) unless $m;
            return transition($i,'admit',{manifest=>refs_json($m)});
        }
        my $m = read_json($r->{manifest});
        if ($state eq 'materializing') {
            for my $p (@{$m->{items}}) {
                next if $instance{$p->{instance}};
                my $work_ref = work($r,$p->{work_id},$p->{instructions},$p->{criteria});
                start($p->{instance},$child,{
                    title=>$p->{id}, parent=>$i->{id}, work=>$work_ref, spec=>$r->{spec},
                    spec_id=>$r->{spec_id},target=>$r->{target},
                    provider=>$r->{provider}, mode=>$p->{mode}, delivery_branch=>TelosDelivery::target($p->{instance}),
                    resources=>refs_json($p->{resources}), obligations=>refs_json($p->{obligations}),
                    dependencies=>refs_json([map {
                        my $id = $_;
                        (grep { $_->{id} eq $id } @{$m->{items}})[0]{instance};
                    } @{$p->{requires}}]),
                });
                return {instance=>$p->{instance},event=>'work_materialized'};
            }
            return transition($i,'activate',{});
        }
        return transition($i,'observe',{}) unless @{$m->{items}};
        my %by_id = map { $_->{id}=>$_ } @{$m->{items}};
        my @children = map { $instance{$_->{instance}} // die "Missing materialized Work instance\n" } @{$m->{items}};
        my @active = grep { $_->{definition} eq $child && $_->{state} ne 'awaiting_inputs' && !is_terminal($_) } @$instances;
        my %resources = map { $_=>1 } map { @{read_json($_->{refs}{resources})} } @active;
        for my $p (sort { $b->{priority}<=>$a->{priority} || $a->{id} cmp $b->{id} } @{$m->{items}}) {
            my $pending = $instance{$p->{instance}};
            next unless $pending->{state} eq 'awaiting_inputs';
            my @pre = map { $instance{$by_id{$_}{instance}} } @{$p->{requires}};
            if (grep { is_terminal($_) && $_->{state} ne 'done' } @pre) {
                return transition($pending,'cancel',{reason=>'A required predecessor did not integrate'});
            }
            next if @active >= $r->{parallel} || grep { $_->{state} ne 'done' } @pre;
            next if grep { $resources{$_} } @{$p->{resources}};
            my @tips = map { all_refs($_)->{integrated_commit} // die "Missing prerequisite integration receipt\n" } @pre;
            my $branch = TelosDelivery::target($p->{instance});
            my $base = eval { merge_into($branch,$r->{base_commit},@tips) };
            return transition($pending,'cancel',{reason=>$@ || 'Cannot prepare prerequisite inputs'}) unless $base;
            return $p->{mode} eq 'verify'
                ? transition($pending,'verify_source',{base_commit=>$base,candidate=>$base})
                : transition($pending,'start_work',{base_commit=>$base});
        }
        next if grep { !is_terminal($_) } @children;
        return transition($i,'block',{reason=>'At least one Work item did not integrate'})
            if grep { $_->{state} ne 'done' } @children;
        return transition($i,'block',{reason=>'Delivery target moved during implementation'})
            if $target ne $r->{base_commit};
        my @tips = map { all_refs($_)->{integrated_commit} // die "Missing integration receipt\n" } @children;
        my $candidate = eval { merge_into("refs/heads/servitor/actualization/$i->{id}",$target,@tips) };
        return transition($i,'block',{reason=>$@ || 'Cannot combine implementation candidates'}) unless $candidate;
        my $work_ref;
        if (@children == 1) {
            $work_ref = $children[0]{refs}{work};
        } else {
            my $criteria = join "\n",map { "- $_->{criterion}" } @{read_json($r->{gaps})};
            $work_ref = work($r,identifier($i->{id},'combined-verification'),
                'Verify the integrated tree containing the completed Work. Do not edit the candidate.',$criteria);
        }
        return transition($i,'assembled',{candidate=>$candidate,base_commit=>$candidate,work=>$work_ref});
    }

    return unless @$gaps;
    return if grep { !is_terminal($_) } @parents;
    my $key = identifier($cfg->{spec_id},$spec->{revision},$cfg->{target},$target,$gaps);
    my $id = "actualization-$key";
    return if $instance{$id};
    for my $definition ($parent,$child) {
        TelosInterview::install_definition($definition,1,"$root/workflows/$definition-v1.json");
    }
    start($id,$parent,{
        title=>"Actualize $spec->{title}", spec=>"telos:spec:$cfg->{spec_id}:$spec->{revision}",
        spec_id=>$cfg->{spec_id},spec_revision=>$spec->{revision},base_commit=>$target,
        target=>$cfg->{target},provider=>$cfg->{provider},parallel=>$cfg->{parallel},
        gaps=>refs_json($gaps),active_work=>refs_json([map {
            {ref=>$_->{ref},spec_revision=>$_->{spec_revision},instructions=>$_->{instructions},criteria=>$_->{criteria}}
        } @work]),
    });
    return {instance=>$id,event=>'planning_requested'};
}
1;
