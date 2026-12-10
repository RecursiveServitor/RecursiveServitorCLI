package ExecutionResult;
use strict;
use warnings;
use JSON::PP qw(decode_json);

sub valid_result {
    my ($result) = @_;
    return !(ref($result) ne 'HASH' || !defined $result->{outcome} || ref($result->{outcome})
            || $result->{outcome} !~ /\A[a-zA-Z0-9_-]+\z/ || ref($result->{refs}) ne 'HASH'
            || grep { !/\A[a-zA-Z0-9_][a-zA-Z0-9_-]*\z/ || !defined($result->{refs}{$_})
                || ref($result->{refs}{$_}) || !length($result->{refs}{$_})
                || index($result->{refs}{$_}, "\0") >= 0 } keys %{$result->{refs} // {}});
}

sub read_json {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "Open result $path: $!\n";
    local $/;
    return decode_json(<$fh>);
}

sub read_contract {
    my $contract = read_json($_[0]);
    die "Expected outcomes in result contract\n" unless ref($contract) eq 'HASH' && keys %$contract;
    for my $outcome (keys %$contract) {
        my $refs = $contract->{$outcome};
        my %seen;
        die "Invalid result contract for $outcome\n" unless $outcome =~ /\A[a-zA-Z0-9_-]+\z/
            && ref($refs) eq 'ARRAY' && !grep { !defined || ref || !/\A[a-zA-Z0-9_][a-zA-Z0-9_-]*\z/ || $seen{$_}++ } @$refs;
    }
    return $contract;
}

sub read_result {
    my $result = read_json($_[0]);
    die "Invalid structured result\n" unless valid_result($result);
    return $result;
}
sub unwrap_fenced_result {
    my ($path) = @_;
    open my $input, '<:raw', $path or die "Open result $path: $!\n";
    my $raw = do { local $/; <$input> };
    close $input or die "Close result $path: $!\n";
    my ($json) = ($raw // '') =~ /\A\s*```(?:json)?[ \t]*\r?\n(.*?)\r?\n```\s*\z/s;
    return unless defined $json && valid_result(eval { decode_json($json) });
    open my $output, '>:raw', $path or die "Open result $path: $!\n";
    print {$output} $json, "\n" or die "Write result $path: $!\n";
    close $output or die "Close result $path: $!\n";
}
1;
