package ProjectScope;

use strict;
use warnings;
use Cwd qw(abs_path);
use Runs;

sub key {
    return $ENV{SERVITOR_CONTROL_PROJECT} if length($ENV{SERVITOR_CONTROL_PROJECT} // '');
    my $root = Runs::project();
    return "dir:$root" unless -e "$root/.git";
    open my $git, '-|', 'git', '-C', $root, 'rev-parse', '--path-format=absolute',
        '--git-common-dir' or die "git: $!";
    local $/;
    my $path = <$git>;
    unless (close $git) {
        exit 78 if $ENV{SERVITOR_API_ERRORS};
        die "Cannot resolve Git project\n";
    }
    $path =~ s/\n\z//;
    return 'git:' . (abs_path($path) // die "Cannot resolve $path\n");
}

1;
