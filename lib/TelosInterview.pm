package TelosInterview;
use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA qw(sha256_hex);
use Encode qw(encode_utf8);
use File::Basename qw(dirname);
use File::Temp;
use JSON::PP;

our $root = dirname(dirname(abs_path(__FILE__)));
our $definition = 'telos-interview';
our $revision = 1;
our $delivery_revision = 2;

sub is_interview {
    my ($instance) = @_;
    return $instance->{definition} eq $definition
        && ($instance->{revision} == $revision || $instance->{revision} == $delivery_revision);
}

sub policy {
    my ($instance) = @_;
    return unless is_interview($instance);
    open my $role, '<:encoding(UTF-8)', "$root/workflows/telos-interpreter-v1.md" or die $!;
    my $prompt = do { local $/; <$role> };
    if ($instance->{revision} == $delivery_revision) {
        $prompt .= <<'PROMPT';

For propose, also return refs.obligations as a JSON-encoded object with version 1 and a nonempty obligations array. Each entry has id (a stable ASCII identifier), scope, and criterion (an observable, testable requirement). Derive these from the agreed intent and show all criteria for this revision, including retained ones. Preserve the IDs of retained criteria from refs.base_obligations. Phrase delivered behavior so it can be verified on a candidate commit before publication. Leave target advancement and delivery receipts to the controller. Ask for clarification when meaningful criteria are missing. Do not prescribe Work decomposition or queue jobs.
PROMPT
    }
    return {
        definition=>$definition,
        states=>{
            assessing=>{provider=>$instance->{refs}{interpreter_provider} // 'codex', recovery=>{read_only=>JSON::PP::true},
                include_history=>1, prompt=>$prompt, outcomes=>{ask=>'ask',propose=>'propose'}},
            publishing=>{effect=>{adapter=>"$root/effect-providers/telos-interview",target=>$instance->{id}},
                outcomes=>{published=>'publish'}},
        },
    };
}

sub can_archive {
    my ($instance,$action) = @_;
    return is_interview($instance) && $instance->{state} eq 'assessing'
        && $action && $action->{sequence} == $instance->{sequence}
        && ($action->{state} =~ /\A(?:failed|recovery_blocked)\z/
            || ($action->{state} eq 'delivered'
                && (($action->{data}{result}{outcome} // '') eq 'executor_error' || $action->{data}{proposal_error})));
}

sub rows {
    my ($component,@args) = @_;
    @args = map { utf8::is_utf8($_) ? encode_utf8($_) : $_ } @args;
    open my $fh, '-|', "$root/$component", @args or die "Launch $component: $!";
    my @rows = map { decode_json($_) } <$fh>;
    unless (close $fh) {
        my $code = $? >> 8;
        exit $code if $code == 75 || ($ENV{SERVITOR_API_ERRORS} && ($code == 44 || $code == 49));
        die "$component $args[0] $args[1] failed\n";
    }
    return @rows;
}

sub refs_file {
    my ($refs) = @_;
    my $file = File::Temp->new;
    print {$file} encode_json($refs) or die $!;
    $file->flush or die $!;
    return $file;
}

sub install {
    my ($wanted) = @_;
    install_definition($definition,$revision,"$root/workflows/telos-interview-v1.json");
    install_definition($definition,$delivery_revision,"$root/workflows/telos-interview-v2.json")
        if ($wanted // $revision) == $delivery_revision;
}

sub install_definition {
    my ($definition,$revision,$path) = @_;
    my ($head) = grep { $_->{id} eq $definition } rows('workflow','definition','list');
    if (($head ? $head->{revision} : 0) < $revision) {
        # A concurrent start can win the publication. Compare the pinned revision below.
        eval { rows('workflow','definition','publish','--id',$definition,'--expected',$revision-1,'--file',$path); 1 };
    }
    my ($stored) = rows('workflow','definition','show','--id',$definition,'--revision',$revision);
    open my $fh,'<:raw',$path or die $!;
    my $expected = decode_json(do { local $/; <$fh> });
    for my $field (qw(states terminal)) { $expected->{$field} = [sort @{$expected->{$field}}] }
    for my $edge (@{$expected->{transitions}}) { $edge->{requires} = [sort @{$edge->{requires}}] }
    $expected->{transitions} = [sort { $a->{from} cmp $b->{from} || $a->{name} cmp $b->{name} } @{$expected->{transitions}}];
    my $json = JSON::PP->new->canonical;
    for my $key (keys %$expected) {
        die "Installed $definition definition differs from bundled revision $revision\n"
            unless $json->encode([$stored->{$key}]) eq $json->encode([$expected->{$key}]);
    }
}

sub snapshot {
    my ($id) = @_;
    my ($instance) = rows('workflow','instance','show','--id',$id);
    die "Unknown interview definition\n" unless is_interview($instance);
    my @history = grep { $_->{sequence} <= $instance->{sequence} } rows('workflow','transition','history','--id',$id);
    return ($instance,\@history);
}

sub draft_revision { return 'sha256:' . sha256_hex(encode_utf8($_[0])) }

sub proposal {
    my ($instance,$refs) = @_;
    my $draft = $refs->{draft};
    die "Expected a draft\n" unless defined($draft) && !ref($draft) && $draft =~ /\S/ && index($draft,"\0") < 0;
    return {draft=>$draft,draft_revision=>draft_revision($draft)} if $instance->{revision} == $revision;
    return delivery_proposal($draft,$refs->{obligations},$instance->{refs}{delivery_target});
}

sub delivery_proposal {
    my ($draft,$obligations,$target) = @_;
    require TelosObligations;
    die "Expected a draft\n" unless TelosObligations::text($draft);
    my $criteria = eval { decode_json(encode_utf8($obligations // '')) };
    die "Proposal must include version 1 obligations\n" unless ref($criteria) eq 'HASH'
        && keys(%$criteria) == 2 && !ref($criteria->{version}) && ($criteria->{version} // '') eq '1'
        && ref($criteria->{obligations}) eq 'ARRAY' && @{$criteria->{obligations}};
    my %ids;
    for my $item (@{$criteria->{obligations}}) {
        die "Proposal requires unique obligation IDs, scopes and testable criteria\n"
            unless ref($item) eq 'HASH' && keys(%$item) == 3 && TelosObligations::token($item->{id})
                && !$ids{$item->{id}}++ && TelosObligations::text($item->{scope})
                && TelosObligations::text($item->{criterion});
    }
    die "Proposal is missing its delivery target\n" unless TelosObligations::text($target);
    my $digest = TelosObligations::digest([2,$draft,$criteria,$target]);
    return {draft=>$draft,draft_revision=>"sha256:$digest",delivery_target=>$target,obligations=>$criteria->{obligations}};
}

sub approved {
    my ($instance,$history,$operation) = @_;
    my ($approval) = grep { $_->{operation_id} eq $operation && $_->{name} eq 'approve' } @$history;
    die "Missing approval for candidate\n" unless $approval;
    my ($source) = grep { $_->{sequence} == $approval->{expected} && $_->{name} eq 'propose' } @$history;
    die "Missing approved proposal\n" unless $source;
    my $proposal = proposal($instance,$source->{refs});
    die "Approved draft differs\n" unless $proposal->{draft_revision} eq $approval->{refs}{candidate};
    return ($approval,$proposal);
}
1;
