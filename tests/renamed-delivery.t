#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;

$ENV{SERVITOR_RENAMED_DELIVERY} = 1;
exec $^X, "$FindBin::Bin/intent-delivery.t" or die $!;
