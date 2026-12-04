#!/usr/bin/env bash
# fm-notion-card-lib.sh - shared syntactic Notion page identity parsing.
# fm_notion_card_id <text> [reason]: print a normalized page id, else nothing.
# Default input is one HTTPS Notion URL; reason mode accepts only notion.so URLs
# or a standalone 32-hex page id among prose tokens. This does not prove the page exists or is
# on a board; fm-captain-board.sh owns that live proof.
# text mode accepts prose containing any supported Notion URL or a bare id,
# without changing reason mode's narrower hold-authoring policy.
fm_notion_card_id() {
  printf '%s\n' "$1" | perl -e '
    local $/; $_ = <STDIN>;
    my @tokens = $ARGV[0] ne "url" ? split(/[\s<>"()]+/) : ($_);
    for my $token (@tokens) {
      $token =~ s/[,;.!]+$// if $ARGV[0] ne "url";
      if ($ARGV[0] ne "url" && $token =~ /^[0-9a-f]{32}$/i) {
        print lc $token; last;
      }
      next unless $token =~ m{^https://([a-z0-9-]+\.)?notion\.(so|site|com)/([^?#]*)}i;
      next if $ARGV[0] eq "reason" && lc($2) ne "so";
      my @ids = $3 =~ /(?<![0-9a-f])([0-9a-f]{32}|[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})(?![0-9a-f])/gi;
      if (@ids) { ($_ = lc $ids[-1]) =~ s/-//g; print; last; }
    }
  ' -- "${2:-url}"
}
