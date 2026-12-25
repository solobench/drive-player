#!/usr/bin/perl
# Builds a folder of small ".stream" shortcut files that mirrors the videos on
# Google Drive, so they can be browsed in Finder. Each shortcut holds the
# video's Drive path; double-clicking it opens the Stream in VLC app, which
# plays that video. The folder is updated in place, so open Finder windows
# stay valid. Only "*.stream" files, and folders left empty, are ever removed.
use strict;
use warnings;
use File::Path qw(make_path);
use File::Find;
use Time::Local qw(timelocal);
use Encode qw(decode encode);
use Unicode::Normalize qw(NFC);

# The Mac disk treats names that differ only by case or accent form as one, so compare them that way.
sub same { return encode('UTF-8', lc(NFC(decode('UTF-8', $_[0])))); }

my ($index, $root, $strip) = @ARGV;   # $strip: leading Drive folder not repeated locally
die "usage: tree.pl <index.tsv> <folder>\n" unless defined $root && defined $index && -f $index;
my $marker = "$root/.stream-in-vlc";

# Refuse to take over a folder somebody else made.
if (-e $root && !-e $marker) {
    die "REFUSE: $root exists and is not a folder\n" unless -d $root;
    opendir(my $dh, $root) or die "cannot read $root: $!\n";
    my @other = grep { $_ ne '.' && $_ ne '..' && $_ ne '.DS_Store' } readdir($dh);
    closedir $dh;
    die "REFUSE: $root already exists and was not made by Stream in VLC\n" if @other;
}
make_path($root);
unless (-e $marker) {
    open(my $m, '>', $marker) or die "cannot write marker: $!\n";
    print $m "Made by Stream in VLC. It is rebuilt from Google Drive, so it is safe to delete.\n";
    close $m;
}

# One Drive path component -> a safe local file name (bytes in, bytes out).
sub clean {
    my ($bytes, $suffix) = @_;
    my $s = decode('UTF-8', $bytes);
    $s =~ s/[\x00-\x1f\x7f]/ /g;
    $s = '_' if $s eq '' || $s eq '.' || $s eq '..';
    chop $s while length(encode('UTF-8', $s . $suffix)) > 250;
    return encode('UTF-8', $s . $suffix);
}

my (%want, %wantdir, %newest);
my ($made, $kept, $removed) = (0, 0, 0);

open(my $in, '<', $index) or die "cannot read the video list: $!\n";
while (my $line = <$in>) {
    chomp $line;
    my ($size, $path, $mtime) = split /\t/, $line, 3;
    next unless defined $path && length $path;
    my @parts = split m{/}, $path;
    shift @parts if defined $strip && @parts > 1 && $parts[0] eq $strip;
    my $file = pop @parts;
    next unless defined $file && length $file;

    my $dir = $root;
    for my $p (@parts) {
        $dir .= '/' . clean($p, '');
        $wantdir{same($dir)} = 1;
    }
    my $full = $dir . '/' . clean($file, '.stream');
    $want{same($full)} = 1;

    my $content = "$path\n";
    my $t;
    if (defined $mtime && $mtime =~ /^(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)/) {
        $t = eval { timelocal($6, $5, $4, $3, $2 - 1, $1) };
    }

    if (defined $t) {
        for (my $up = $dir; length $up > length $root; $up =~ s{/[^/]*\z}{}) {
            $newest{$up} = $t if !defined $newest{$up} || $t > $newest{$up};
        }
    }

    if (-f $full) {
        my $old;
        if (open(my $fh, '<', $full)) { local $/; $old = <$fh>; close $fh; }
        if (defined $old && $old eq $content) {
            $kept++;
            utime($t, $t, $full) if defined $t && (stat($full))[9] != $t;
            next;
        }
    }
    make_path($dir) unless -d $dir;
    my $out;
    unless (open($out, '>', $full)) { warn "skipped one shortcut: $!\n"; next; }
    print $out $content;
    close $out;
    utime($t, $t, $full) if defined $t;
    $made++;
}
close $in;

# Remove shortcuts for videos that are gone, and folders left with nothing in them.
finddepth({
    no_chdir => 1,
    wanted   => sub {
        my $p = $File::Find::name;
        return if $p eq $root;
        return if -l $p;
        if (-f $p) {
            if ($p =~ /\.stream\z/ && !$want{same($p)}) { $removed++ if unlink $p; }
        }
        elsif (-d $p && !$wantdir{same($p)}) {
            if (opendir(my $dh, $p)) {
                my @left = grep { $_ ne '.' && $_ ne '..' } readdir($dh);
                closedir $dh;
                if (!@left || (@left == 1 && $left[0] eq '.DS_Store')) {
                    unlink "$p/.DS_Store" if @left;
                    rmdir $p;
                }
            }
        }
    },
}, $root);

# Date each folder by its newest video, so Finder can sort new things first.
utime($newest{$_}, $newest{$_}, $_) for keys %newest;

print "$made new, $kept unchanged, $removed removed\n";
