package AttemptProgress;
use strict;
use warnings;
use Fcntl qw(:DEFAULT :flock);
use File::Path qw(make_path);
use JSON::PP qw(encode_json decode_json);
use Runs;

our $limit = 256 * 1024;
my $uuid = qr/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/;

sub path {
    my ($attempt) = @_;
    die "Invalid attempt ID\n" unless defined($attempt) && $attempt =~ $uuid;
    return "$Runs::dir/attempt-progress/$attempt";
}

sub emit {
    my ($text) = @_;
    return unless length($ENV{SERVITOR_ATTEMPT_ID} // '') && defined($text) && length($text);
    my $path = path($ENV{SERVITOR_ATTEMPT_ID});
    $text =~ s/[\x00-\x08\x0b-\x1f\x7f]//g;
    my $line = encode_json({at=>time(), text=>substr($text, 0, 1000)}) . "\n";
    my $end = encode_json({at=>time(), truncated=>JSON::PP::true}) . "\n";
    make_path("$Runs::dir/attempt-progress", {mode=>0700});
    sysopen my $fh, $path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0600 or die "$path: $!";
    flock($fh, LOCK_EX) or die "$path: $!";
    my $size = -s $fh;
    if ($size < $limit) {
        # Reserve room for a final marker. Padding makes a capped file unambiguous to other writers.
        if ($size + length($line) + 128 > $limit) {
            $line = (' ' x ($limit - $size - length($end))) . $end;
        }
        my $written = syswrite($fh, $line);
        if (!defined($written) || $written != length($line)) {
            truncate($fh, $size) or die "$path: $!";
            die "Incomplete progress record\n";
        }
    }
    close $fh or die "$path: $!";
}

sub read_page {
    my ($attempt, $after) = @_;
    my $path = path($attempt);
    my $reply = {cursor=>0, events=>[], more=>JSON::PP::false, gap=>JSON::PP::false};
    unless (sysopen my $fh, $path, O_RDONLY | O_NOFOLLOW) {
        die "$path: $!" unless $!{ENOENT};
        $reply->{gap} = JSON::PP::true if $after;
        return $reply;
    } else {
        flock($fh, LOCK_SH) or die "$path: $!";
        my $size = -s $fh;
        if ($after > $size ||
            ($after && (!seek($fh, $after - 1, 0) || (getc($fh) // '') ne "\n"))) {
            $reply->{gap} = JSON::PP::true;
            $after = 0;
        }
        seek($fh, $after, 0) or die "$path: $!";
        while (tell($fh) - $after < 16 * 1024 && defined(my $line = <$fh>)) {
            push @{$reply->{events}}, decode_json($line);
        }
        $reply->{cursor} = tell($fh);
        $reply->{more} = JSON::PP::true if $reply->{cursor} < $size;
        return $reply;
    }
}

1;
