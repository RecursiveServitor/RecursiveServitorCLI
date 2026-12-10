package ProviderAdapter;
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use Runs ();

my $bundled = dirname(dirname(abs_path(__FILE__))) . '/providers';

sub name {
    return defined $_[0] && !ref($_[0]) && $_[0] =~ /\A[a-z0-9]+(?:[-_][a-z0-9]+)*\z/;
}

sub project_root {
    my $checkout = Runs::project();
    return ($ENV{SERVITOR_PROVIDER_WORKSPACE} // '') eq $checkout
        ? ($ENV{SERVITOR_PROVIDER_PROJECT} // $checkout) : $checkout;
}

sub directories {
    return (project_root() . '/.servitor/providers', $bundled);
}

sub path {
    my ($name) = @_;
    return unless name($name);
    for my $dir (directories()) {
        my $file = "$dir/$name";
        return $file if -f $file && -x _;
    }
    return;
}

sub available {
    my %providers;
    for my $dir (directories()) {
        next unless opendir(my $dh, $dir);
        for my $name (readdir $dh) {
            next unless name($name) && !exists $providers{$name};
            my $file = "$dir/$name";
            $providers{$name} = $file if -f $file && -x _;
        }
    }
    return map { $providers{$_} } sort keys %providers;
}

1;
