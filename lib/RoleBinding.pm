package RoleBinding;

use strict;
use warnings;
use Cwd qw(abs_path);
use Digest::SHA qw(sha256_hex);
use Encode qw(encode_utf8);
use Fcntl qw(O_RDONLY O_NONBLOCK);
use JSON::PP;
use MIME::Base64 qw(encode_base64 decode_base64);

my $json = JSON::PP->new->canonical->utf8;

sub strings {
    my ($list) = @_;
    return ref($list) eq 'ARRAY' && !grep { !defined || ref || !length || /[\x00\r\n]/ } @$list;
}

sub role_path {
    return defined($_[0]) && !ref($_[0]) && $_[0] =~ m{\A[^/]+(?:/[^/]+)*\z}
        && $_[0] !~ m{(?:\A|/)\.{1,2}(?:/|\z)|[\x00\r\n]};
}

sub validate {
    my ($config) = @_;
    die "Invalid role bindings\n" unless ref($config) eq 'HASH'
        && strings($config->{common} // []) && ref($config->{rules} // []) eq 'ARRAY';
    die "Invalid common role path\n" if grep { !role_path($_) } @{$config->{common} // []};
    for my $rule (@{$config->{rules} // []}) {
        die "Invalid role binding rule\n" unless ref($rule) eq 'HASH'
            && !ref($rule->{scope}) && ($rule->{scope} // '') =~ /\A(?:activity|task)\z/
            && strings($rule->{all}) && @{$rule->{all}}
            && strings($rule->{files}) && @{$rule->{files}}
            && !grep { !role_path($_) } @{$rule->{files}};
    }
}

sub digest {
    my ($files) = @_;
    return sha256_hex($json->encode([map { [$_->{path}, $_->{sha256}] } @$files]));
}

sub pin {
    my ($config, $root, $data) = @_;
    my $work = $data->{work} // {};
    my %tags = (
        activity => {map { $_ => 1 } @{$data->{tags}}},
        task => {map { $_ => 1 } @{$work->{tags} // []}},
    );
    my $rules = $config->{rules} // [];
    my $selected;
    for my $scope (qw(activity task)) {
        ($selected) = grep {
            my $rule = $rules->[$_];
            $rule->{scope} eq $scope && !grep { !$tags{$scope}{$_} } @{$rule->{all}}
        } 0 .. $#$rules;
        last if defined $selected;
    }
    my @paths = (@{$config->{common} // []}, defined($selected) ? @{$rules->[$selected]{files}} : ());
    my @files;
    my $root_prefix = $root eq '/' ? '/' : "$root/";
    for my $path (@paths) {
        my $filename = utf8::is_utf8($path) ? encode_utf8($path) : $path;
        my $source = abs_path("$root/$filename");
        die "Cannot pin role $path inside the project checkout\n"
            unless defined($source) && index($source, $root_prefix) == 0 && -f $source;
        sysopen my $fh, $source, O_RDONLY | O_NONBLOCK or die "Cannot read role $path: $!\n";
        die "Cannot read non-regular role $path\n" unless -f $fh;
        binmode $fh, ':raw';
        my $bytes = '';
        while (1) {
            my $count = read $fh, my $chunk, 65536;
            die "Cannot read role $path: $!\n" unless defined $count;
            last if !$count;
            $bytes .= $chunk;
        }
        push @files, {path => $path, sha256 => sha256_hex($bytes), base64 => encode_base64($bytes, '')};
    }
    return {
        task => $work->{ref}, instance => $data->{instance}, sequence => $data->{sequence},
        task_tags => [sort keys %{$tags{task}}], activity_tags => [sort keys %{$tags{activity}}],
        rule => defined($selected) ? {index => $selected, scope => $rules->[$selected]{scope}} : undef,
        policy_digest => $data->{policy_digest}, digest => digest(\@files), files => \@files,
    };
}

sub verified_files {
    my ($binding) = @_;
    die "Pinned role bundle is missing or corrupt\n" unless ref($binding->{files}) eq 'ARRAY';
    for my $file (@{$binding->{files}}) {
        die "Pinned role bundle is missing or corrupt\n" unless ref($file) eq 'HASH' && role_path($file->{path});
        my $bytes = decode_base64($file->{base64} // '');
        die "Pinned role $file->{path} is missing or corrupt\n" unless defined($file->{base64})
            && $file->{base64} eq encode_base64($bytes, '') && sha256_hex($bytes) eq ($file->{sha256} // '');
    }
    die "Pinned role bundle is missing or corrupt\n" unless ($binding->{digest} // '') eq digest($binding->{files});
    return $binding->{files};
}

sub render {
    my ($binding, $output) = @_;
    my $files = verified_files($binding);
    for my $file (@$files) {
        print {$output} '[Role: ', encode_utf8($file->{path}), "]\n",
            decode_base64($file->{base64}), "\n\n" or die "Write role prefix: $!\n";
    }
    return @$files ? $files->[-1]{path} : '';
}

sub receipt {
    my ($binding) = @_;
    my $files = ref($binding->{files}) eq 'ARRAY' ? $binding->{files} : [];
    return {%$binding, files => [map { {path => $_->{path}, sha256 => $_->{sha256}} } grep { ref($_) eq 'HASH' } @$files]};
}

1;
