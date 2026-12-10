package ProviderAdapter;
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname);

my $lookup = dirname(abs_path(__FILE__)) . '/provider-adapters';

sub project_root {
    open my $reader, '-|', $lookup, '--project-root' or die "Provider project lookup: $!";
    local $/ = "\0";
    my $root = <$reader>;
    close $reader or die "Could not resolve the provider project\n";
    chomp $root;
    return $root;
}

sub available {
    my ($name) = @_;
    return defined($name) && !ref($name) && system($lookup,'--has',$name) == 0;
}

1;
