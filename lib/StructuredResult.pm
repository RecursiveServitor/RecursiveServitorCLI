package StructuredResult;
use strict;
use warnings;
use ExecutionResult;
use JSON::PP;

sub object {
    my (%properties) = @_;
    return {type=>'object', properties=>\%properties, required=>[sort keys %properties],
        additionalProperties=>JSON::PP::false};
}

sub schema {
    my ($contract) = @_;
    my $value = {type=>'string', minLength=>1};
    my $extra = object(key=>{type=>'string',pattern=>'^[A-Za-z0-9_][A-Za-z0-9_-]*$'}, value=>$value);
    my @branches;
    for my $outcome (sort keys %$contract) {
        my $refs = object(map { $_ => $value } @{$contract->{$outcome}});
        push @branches, object($outcome => object(refs=>$refs, extra_refs=>{
            type=>'array', items=>$extra, description=>'Additional references. Use an empty array when none are needed.'}));
    }
    return object(result => {anyOf=>\@branches, description=>'Select the outcome by its property name.'});
}

sub decode_result {
    my ($contract, $wire) = @_;
    die "Invalid structured result\n" unless ref($wire) eq 'HASH';
    my $branch = $wire->{result};
    die "Expected a single structured outcome\n" unless ref($branch) eq 'HASH' && keys(%$branch) == 1;
    my ($outcome) = keys %$branch;
    my $fields = $branch->{$outcome};
    die "Unexpected structured outcome\n" unless exists $contract->{$outcome} && ref($fields) eq 'HASH';
    my $refs = $fields->{refs};
    my $extra = $fields->{extra_refs};
    die "Invalid structured references\n" unless ref($refs) eq 'HASH' && ref($extra) eq 'ARRAY';
    for my $key (@{$contract->{$outcome}}) {
        die "Missing required ref $key\n" unless exists $refs->{$key};
    }
    for my $entry (@$extra) {
        die "Invalid extra reference\n" unless ref($entry) eq 'HASH' && defined($entry->{key}) && !ref($entry->{key});
        my $key = $entry->{key};
        die "Duplicate reference $key\n" if exists $refs->{$key};
        $refs->{$key} = $entry->{value};
    }
    my $result = {outcome=>$outcome, refs=>$refs};
    die "Invalid structured result\n" unless ExecutionResult::valid_result($result);
    return $result;
}
1;
