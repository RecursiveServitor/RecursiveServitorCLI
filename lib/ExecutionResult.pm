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

sub read_result {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "Open result $path: $!\n";
    local $/;
    my $result = decode_json(<$fh>);
    die "Invalid structured result\n" unless valid_result($result);
    return $result;
}
1;
