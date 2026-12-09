package ProviderCommand;
use strict;
use warnings;
use File::Temp ();
use JSON::PP;

sub invoke {
    my ($config,$op,$request,$kind) = @_;
    my $in = File::Temp->new(TMPDIR => 1);
    print {$in} encode_json($request);
    seek($in,0,0) or die $!;
    my $err = File::Temp->new(TMPDIR => 1);
    my $pid = open my $out, '-|';
    die "fork: $!" unless defined $pid;
    unless ($pid) {
        open STDIN,'<&',$in or die $!;
        open STDERR,'>&',$err or die $!;
        chdir $config->{project_dir} or die $!;
        exec 'timeout','-k','2','60',$config->{provider},$op or die $!;
    }
    local $/;
    my $response = <$out>;
    unless (close $out) {
        seek($err,0,0);
        die "$kind $op failed: " . (<$err> // '') . "\n";
    }
    return decode_json($response);
}

1;
