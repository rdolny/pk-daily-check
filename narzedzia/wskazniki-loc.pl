#!/usr/bin/env perl
# Tabela dopuszczalnych wskaźników pól MARC 21 z zestawień Library of Congress
# (ecbdlist – BIB, ecadlist – AUT). Wypisuje fragment do wklejenia w
# pk-daily-check.pl (%WSKAZNIKI): "tag ind1 ind2", # = spacja (wskaźnik
# nieokreślony albo „brak informacji”), np. "245 01 0123456789".
# Pomija pola i wartości oznaczone [OBSOLETE] oraz pola [LOCAL].
#
#   narzedzia/wskazniki-loc.pl            # pobiera zestawienia z loc.gov
#   narzedzia/wskazniki-loc.pl bib.html aut.html
use v5.36;
use utf8;
use open qw( :std :encoding(UTF-8) );
use HTTP::Tiny;

my %URL = (
    BIB => 'https://www.loc.gov/marc/bibliographic/ecbdlist.html',
    AUT => 'https://www.loc.gov/marc/authority/ecadlist.html',
);

my %plik;
@plik{qw( BIB AUT )} = @ARGV if @ARGV == 2;

for my $typ (qw( AUT BIB )) {
    my $html = $plik{$typ} ? do { local ( @ARGV, $/ ) = $plik{$typ}; <> } : pobierz( $URL{$typ} );
    my ( $wersja, $tab ) = parsuj($html);
    say "    # $typ: $URL{$typ}";
    say "    # $wersja" if $wersja;
    say "    $typ => '";
    my @tagi = sort keys %$tab;
    while ( my @w = splice @tagi, 0, 4 ) {
        say '        ', join '  ', map { sprintf '%s %s %s', $_, @{ $tab->{$_} } } @w;
    }
    say "    ',";
}

sub pobierz ($url) {
    my $r = HTTP::Tiny->new( agent => 'Mozilla/5.0 (pk-daily-check)', timeout => 60 )->get($url);
    die "$url: $r->{status} $r->{reason}\n" unless $r->{success};
    utf8::decode( my $t = $r->{content} );
    return $t;
}

# { tag => [ ind1, ind2 ] }
sub parsuj ($html) {
    $html =~ s/<[^>]*>//g;
    $html =~ s/&nbsp;/ /g;
    $html =~ s/&amp;/&/g;
    my ($wersja) = $html =~ /(Update No\. \d+ \([^)]*\) through Update No\. \d+ \([^)]*\))/;
    my ( %tab, $tag, $poz, $pomin_poz, %wart );
    my $zamknij = sub {
        return unless defined $tag;
        my @ind = map { $wart{$_} // '' } 1, 2;
        $tab{$tag} = [ map { length $_ ? $_ : '#' } @ind ] if grep { length } @ind;
        ( $tag, %wart ) = ();
    };
    for my $l ( split /\r?\n/, $html ) {
        if ( $l =~ /^(\d{3}) - (.*)$/ ) {
            $zamknij->();
            my ( $t, $opis ) = ( $1, $2 );
            next if $opis =~ /\[(OBSOLETE|LOCAL)\]/ || $t =~ /^00/;
            $tag = $t;
            ( $poz, $pomin_poz ) = ();
            next;
        }
        next unless defined $tag;
        if ( $l =~ /^ {3}\S/ ) { $poz = undef; next }    # Subfield Codes itp.
        if ( $l =~ /^ {6}(First|Second)\b(.*)$/ ) {
            $poz       = $1 eq 'First' ? 1 : 2;
            $pomin_poz = $2 =~ /OBSOLETE/;
            $wart{$poz} //= '' unless $pomin_poz;
            next;
        }
        next unless $poz && !$pomin_poz;
        next unless $l =~ /^ {9}(#|\d-\d|\d|[a-z])(?=\s|-|$)(.*)$/;
        my ( $w, $opis ) = ( $1, $2 );
        next if $opis =~ /OBSOLETE/;
        my @z = $w =~ /^(\d)-(\d)$/ ? ( $1 .. $2 ) : ($w);
        for my $z (@z) { $wart{$poz} .= $z unless index( $wart{$poz}, $z ) >= 0 }
    }
    $zamknij->();
    # Kolejność: # na początku, potem cyfry i litery
    for my $v ( values %tab ) {
        $_ = join '', sort { ( $a eq '#' ? -1 : 0 ) <=> ( $b eq '#' ? -1 : 0 ) || $a cmp $b } split //, $_ for @$v;
    }
    return ( $wersja, \%tab );
}
