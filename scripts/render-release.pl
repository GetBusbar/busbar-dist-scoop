#!/usr/bin/env perl
# Stage manifests only. APPROVED_DIGEST comes from the verified owner-signed
# handoff, never by hashing the downloaded SHA256SUMS at publication time.
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use JSON::PP;

@ARGV >= 4 or die "usage: render-release.pl TAG SHA256SUMS APPROVED_DIGEST OUT [PACKAGE ...]\n";
my ($tag, $manifest, $approved, $out, @packages) = @ARGV;
$tag =~ /\Av((?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2})\z/
    or die "expected stable vMAJOR.MINOR.PATCH\n";
my $version = $1;
$version !~ /\A(?:0\.|1\.[0-5]\.)/ or die "requires Busbar 1.6.0 or later\n";
open my $input, '<:raw', $manifest or die "$manifest: $!\n";
my $sums = do { local $/; <$input> };
close $input or die "$manifest: $!\n";
sha256_hex($sums) eq $approved or die "unapproved SHA256SUMS\n";
my %hashes;
for (split /\n/, $sums) {
    /\A([0-9a-f]{64}) [ *](\S+)\z/ or die "invalid SHA256SUMS entry\n";
    !exists $hashes{$2} or die "duplicate entry for $2\n";
    $hashes{$2} = $1;
}
# ZIP names are unversioned. Check the versioned SBOM in the same signed list.
exists $hashes{"busbar-$tag.cdx.json"} or die "missing SBOM for $tag\n";

my %description = (
    'busbar' => 'All-in-one LLM gateway with bundled plugins',
    'busbar-lite' => 'Minimal LLM gateway engine for signed drop-in plugins',
    'busbar-migrate' => 'Standalone Busbar 1.5.5 to 1.6.0 configuration migration tool',
);
@packages = sort keys %description unless @packages;
my $base = 'https://getbusbar.com/download/busbar';
my $update = $base . '/v$version';
my (%output, %used);
for my $name (@packages) {
    exists $description{$name} or die "unknown package $name\n";
    my $asset = "$name-x86_64-pc-windows-msvc.zip";
    my $hash = $hashes{$asset} // die "missing $asset\n";
    !$used{$hash}++ or die "duplicate checksum for $asset\n";
    $output{$name} = JSON::PP->new->canonical->pretty->encode({
        version => $version, description => $description{$name},
        homepage => 'https://getbusbar.com', license => 'Apache-2.0',
        architecture => { '64bit' => { url => "$base/$tag/$asset", hash => $hash } },
        bin => "$name.exe",
        checkver => { url => "$base/latest.json", jsonpath => '$.version' },
        autoupdate => {
            architecture => { '64bit' => { url => "$update/$asset" } },
            hash => { url => "$update/SHA256SUMS" },
        },
    });
}
mkdir $out or die "$out: $!\n";
for my $name (@packages) {
    open my $file, '>:raw', "$out/$name.json" or die "$name: $!\n";
    print {$file} $output{$name} or die "$name: $!\n";
    close $file or die "$name: $!\n";
}
