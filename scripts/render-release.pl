#!/usr/bin/env perl
# Stage manifests only. APPROVED_DIGEST comes from the verified owner-signed
# handoff, never by hashing the downloaded SHA256SUMS at publication time.
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use File::Basename qw(dirname);
use File::Path qw(remove_tree);
use File::Temp qw(tempdir);
use JSON::PP;

my $usage = "usage: render-release.pl [--migrate-sums FILE --migrate-digest DIGEST] TAG SHA256SUMS APPROVED_DIGEST OUT [PACKAGE ...]\n";
my ($migrate_manifest, $migrate_approved);
my @positional;
while (@ARGV) {
    my $arg = shift @ARGV;
    if ($arg eq '--migrate-sums') {
        die "duplicate --migrate-sums option\n" if defined $migrate_manifest;
        @ARGV or die $usage;
        $migrate_manifest = shift @ARGV;
    } elsif ($arg =~ /\A--migrate-sums=(.*)\z/s) {
        die "duplicate --migrate-sums option\n" if defined $migrate_manifest;
        $migrate_manifest = $1;
    } elsif ($arg eq '--migrate-digest') {
        die "duplicate --migrate-digest option\n" if defined $migrate_approved;
        @ARGV or die $usage;
        $migrate_approved = shift @ARGV;
    } elsif ($arg =~ /\A--migrate-digest=(.*)\z/s) {
        die "duplicate --migrate-digest option\n" if defined $migrate_approved;
        $migrate_approved = $1;
    } elsif ($arg eq '--') {
        push @positional, @ARGV;
        last;
    } elsif ($arg =~ /\A-/) {
        die "unknown option $arg\n$usage";
    } else {
        push @positional, $arg;
    }
}

@positional >= 4 or die $usage;
if (defined($migrate_manifest) != defined($migrate_approved)) {
    die "--migrate-sums and --migrate-digest must be supplied together\n";
}
my ($tag, $manifest, $approved, $out, @packages) = @positional;
$tag =~ /\Av((?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2})\z/
    or die "expected stable vMAJOR.MINOR.PATCH\n";
my $version = $1;
$version !~ /\A(?:0\.|1\.[0-5]\.)/ or die "requires Busbar 1.6.0 or later\n";

sub parse_sums {
    my ($path, $expected_digest, $label) = @_;
    open my $input, '<:raw', $path or die "$path: $!\n";
    my $sums = do { local $/; <$input> };
    close $input or die "$path: $!\n";
    sha256_hex($sums) eq $expected_digest or die "unapproved $label\n";
    my %hashes;
    for (split /\n/, $sums) {
        /\A([0-9a-f]{64}) [ *](\S+)\z/ or die "invalid $label entry\n";
        !exists $hashes{$2} or die "duplicate entry for $2\n";
        $hashes{$2} = $1;
    }
    return \%hashes;
}

my $hashes = parse_sums($manifest, $approved, 'SHA256SUMS');
# Engine Windows filenames are unversioned. Check the versioned SBOM in the same signed list.
exists $hashes->{"busbar-$tag.cdx.json"} or die "missing SBOM for $tag\n";

my $migrate_hashes;
if (defined $migrate_manifest) {
    $migrate_hashes = parse_sums($migrate_manifest, $migrate_approved, 'migrate SHA256SUMS');
    exists $migrate_hashes->{"busbar-migrate-$version.cdx.json"}
        or die "missing busbar-migrate SBOM for $version\n";
}

my %description = (
    'busbar' => 'All-in-one LLM gateway with bundled plugins',
    'busbar-lite' => 'Minimal LLM gateway engine for signed drop-in plugins',
    'busbar-migrate' => 'Standalone Busbar 1.5.5 to 1.6.0 configuration migration tool',
);
@packages = sort keys %description unless @packages;
my $engine_base = 'https://getbusbar.com/download/busbar';
my $migrate_base = 'https://getbusbar.com/download/busbar-migrate';
my (%output, %used);
for my $name (@packages) {
    exists $description{$name} or die "unknown package $name\n";
    !exists $output{$name} or die "duplicate package $name\n";
    my ($base, $asset, $update_asset, $bin, $pkg_hashes);
    if ($name eq 'busbar') {
        $base = $engine_base;
        $asset = 'busbar-x86_64-pc-windows-msvc.zip';
        $update_asset = $asset;
        $bin = 'busbar.exe';
        $pkg_hashes = $hashes;
    } elsif ($name eq 'busbar-lite') {
        $base = $engine_base;
        $pkg_hashes = $hashes;
        $asset = 'busbar-x86_64-pc-windows-msvc-lite.exe';
        $update_asset = $asset;
        $bin = [['busbar-x86_64-pc-windows-msvc-lite.exe', 'busbar-lite']];
    } elsif ($name eq 'busbar-migrate') {
        defined $migrate_hashes
            or die "busbar-migrate requires --migrate-sums and --migrate-digest\n";
        $base = $migrate_base;
        $asset = "busbar-migrate-$version-x86_64-pc-windows-msvc.zip";
        $update_asset = 'busbar-migrate-$version-x86_64-pc-windows-msvc.zip';
        $bin = 'busbar-migrate.exe';
        $pkg_hashes = $migrate_hashes;
    }
    my $hash = $pkg_hashes->{$asset} // die "missing $asset\n";
    !$used{$hash}++ or die "duplicate checksum for $asset\n";
    my $update = $base . '/v$version';
    $output{$name} = JSON::PP->new->canonical->pretty->encode({
        version => $version, description => $description{$name},
        homepage => 'https://getbusbar.com', license => 'Apache-2.0',
        architecture => { '64bit' => { url => "$base/$tag/$asset", hash => $hash } },
        bin => $bin,
        checkver => { url => "$base/latest.json", jsonpath => '$.version' },
        autoupdate => {
            architecture => { '64bit' => { url => "$update/$update_asset" } },
            hash => { url => "$update/SHA256SUMS" },
        },
    });
}
!-e $out or die "$out: File exists\n";
my $stage = tempdir('.render-release.XXXXXX', DIR => dirname($out), CLEANUP => 0);
eval {
    for my $name (@packages) {
        open my $file, '>:raw', "$stage/$name.json" or die "$name: $!\n";
        print {$file} $output{$name} or die "$name: $!\n";
        close $file or die "$name: $!\n";
    }
    rename $stage, $out or die "$out: $!\n";
    1;
} or do {
    my $err = $@ || "failed to write release manifests\n";
    remove_tree($stage, { safe => 0 }) if defined $stage && -d $stage;
    die $err;
};
