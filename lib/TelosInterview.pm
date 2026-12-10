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

sub policy {
    my ($instance) = @_;
    return unless $instance->{definition} eq $definition && $instance->{revision} == $revision;
    open my $role, '<:encoding(UTF-8)', "$root/workflows/telos-interpreter-v1.md" or die $!;
    my $prompt = do { local $/; <$role> };
    return {
        definition=>$definition,
        states=>{
            assessing=>{provider=>$instance->{refs}{interpreter_provider} // 'codex',
                include_history=>1, prompt=>$prompt, outcomes=>{ask=>'ask',propose=>'propose'}},
            publishing=>{effect=>{adapter=>"$root/effect-providers/telos-interview",target=>$instance->{id}},
                outcomes=>{published=>'publish'}},
        },
    };
}

sub can_archive {
    my ($instance,$action) = @_;
    return $instance->{definition} eq $definition && $instance->{state} eq 'assessing'
        && $action && $action->{sequence} == $instance->{sequence}
        && $action->{state} eq 'delivered'
        && ($action->{data}{result}{outcome} // '') eq 'executor_error';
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
    install_definition($definition,$revision,"$root/workflows/telos-interview-v1.json");
}

sub install_definition {
    my ($definition,$revision,$path) = @_;
    my @defs = rows('workflow','definition','list');
    unless (grep { $_->{id} eq $definition } @defs) {
        # A concurrent start can win the publication. Compare the pinned revision below.
        eval { rows('workflow','definition','publish','--id',$definition,'--expected',0,'--file',$path); 1 };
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
    die "Unknown interview definition\n" unless $instance->{definition} eq $definition && $instance->{revision} == $revision;
    my @history = grep { $_->{sequence} <= $instance->{sequence} } rows('workflow','transition','history','--id',$id);
    return ($instance,\@history);
}

sub draft_revision { return 'sha256:' . sha256_hex(encode_utf8($_[0])) }
1;
