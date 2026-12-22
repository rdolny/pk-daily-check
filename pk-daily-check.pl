#!/usr/bin/perl

# Kontrola rekordów MARC 21 z połączonych katalogów (PK).
#
# Czyta zrzuty bezpośrednio w formacie ISO 2709, bez konwersji na XML, dzięki
# czemu rekord z błędnym tagiem nie przerywa pracy. Bez opcji --baza niczego
# w bazie nie zmienia. Opis: README.md

use v5.36;
use utf8;
use open qw( :std :encoding(UTF-8) );

use DBI;
use Encode     qw( decode );
use Fcntl      qw( :flock );
use File::Path qw( make_path remove_tree );
use Getopt::Long;
use HTTP::Tiny;
use JSON::PP;
use MARC::Record;
use MARC::Field;
use MARC::File::XML ( BinaryEncoding => 'utf8', RecordFormat => 'USMARC' );
use POSIX           qw( strftime );
use Time::HiRes     qw( time );
use Unicode::Normalize qw( NFD );

our $KATALOG = '/home/rd/pk-daily-check/kontrola';
my $ARCHIWUM = '/home/rd/polaczone-katalogi';
my $CFG      = '/home/rd/tt/tt.cfg';

my %ZRODLO = (
    AUT => {
        url  => 'https://data.bn.org.pl/db/institutions/authorities-all.marc',
        plik => 'auts-all.marc',
    },
    BIB => {
        url  => 'https://data.bn.org.pl/db/networks/bibs-all.marc',
        plik => 'bibs-all.marc',
    },
);

our %opcje = (
    'od-roku' => 2026,    # starsze lata wydania tylko do TSV
    roznica   => 2,       # rok wydania - rok utworzenia rekordu
    karencja  => 15,      # liczba dni (z dzisiejszym), gdy rekord jest "świeży"
    procesy   => 0,
    limit     => 0,
);

# ----------------------------------------------------------------------------
# Pola MARC 21: 1 - niepowtarzalne, 2 - powtarzalne
# ----------------------------------------------------------------------------

my %RNR = (
    AUT => tabela(
        niepowtarzalne => '
            001 003 005 008 010 040 042 045 066 073 100 110 111 130 147 148
            150 151 155 162 180 181 182 185 378 384 663 664 665 666 675 682
            788
        ',
        powtarzalne => '
            014 016 020 022 023 024 031 034 035 043 046 050 052 053 055 060
            065 070 072 075 080 082 083 086 087 260 335 336 348 360 361 368
            370 371 372 373 374 375 376 377 380 381 382 383 385 386 387 388
            400 410 411 430 447 448 450 451 455 462 480 481 482 485 500 510
            511 530 547 548 550 551 555 562 580 581 582 585 640 641 642 643
            644 645 646 667 670 672 673 677 678 680 681 688 700 710 711 730
            747 748 750 751 755 762 780 781 782 785 856 857 880 883 884 885
        ',
    ),
    BIB => tabela(
        niepowtarzalne => '
            001 003 005 008 010 018 036 038 040 042 044 045 066 100 110 111
            130 240 243 245 254 256 263 306 357 507 514 841 842 844 882
        ',
        powtarzalne => '
            006 007 013 015 016 017 020 022 023 024 025 026 027 028 030 031
            032 033 034 035 037 041 043 046 047 048 050 051 052 055 060 061
            070 071 072 074 080 082 083 084 085 086 088 210 222 242 246 247
            250 251 255 257 258 260 264 270 300 307 310 321 334 335 336 337
            338 340 341 342 343 344 345 346 347 348 351 352 353 355 361 362
            363 365 366 370 377 380 381 382 383 384 385 386 387 388 490 500
            501 502 504 505 506 508 510 511 513 515 516 518 520 521 522 524
            525 526 530 532 533 534 535 536 538 540 541 542 544 545 546 547
            550 552 555 556 561 562 563 565 567 580 581 583 584 585 586 588
            600 610 611 630 647 648 650 651 653 654 655 656 657 658 662 688
            700 710 711 720 730 740 751 752 753 754 758 760 762 765 767 770
            772 773 774 775 776 777 780 785 786 787 788 800 810 811 830 843
            845 850 852 853 854 855 856 857 863 864 865 866 867 868 876 877
            878 880 881 883 884 885 886 887
        ',
    ),
);

# ----------------------------------------------------------------------------
# Dopuszczalne wskaźniki pól danych MARC 21: "tag ind1 ind2", # = spacja.
# Wygenerowane przez narzedzia/wskazniki-loc.pl z zestawień Library of Congress
# (bez wartości i pól wycofanych); pola spoza tabeli nie są sprawdzane.
# ----------------------------------------------------------------------------

my %WSKAZNIKI = wskazniki(
    # AUT: https://www.loc.gov/marc/authority/ecadlist.html
    # Update No. 1 (October 2000) through Update No. 43 (November 2026)
    AUT => '
        010 # #  014 # #  016 #7 #  020 # #
        022 # #  023 01 #  024 78 #  031 # #
        034 # #01  035 # #  040 # #  042 # #
        043 # #  045 #012 #  046 # #  050 # 04
        052 #17 #  053 # 04  055 # 04  060 # 04
        065 # #  066 # #  070 # #  072 # #07
        080 #01 #  082 017 #04  083 017 04  086 #01 #
        087 #01 #  100 013 #  110 012 #  111 012 #
        130 # 0123456789  147 # #  148 # #  150 # #
        151 # #  155 # #  180 # #  181 # #
        182 # #  185 # #  260 # #  335 # #
        336 # #  348 # #  358 # #  360 # #
        361 #01 #  368 # #  370 # #  371 # #
        372 # #  373 # #  374 # #  375 # #
        376 # #  377 # #7  378 # #  380 # #
        381 # #  382 #0123 #  383 #01 #  384 #012 #
        385 # #  386 # #  387 # #  388 #12 #
        400 013 #  410 012 #  411 012 #  430 # 0123456789
        447 # #  448 # #  450 # #  451 # #
        455 # #  462 # #  480 # #  481 # #
        482 # #  485 # #  500 013 #  510 012 #
        511 012 #  530 # 0123456789  547 # #  548 # #
        550 # #  551 # #  555 # #  562 # #
        580 # #  581 # #  582 # #  585 #01 #
        641 # #  642 # #  643 # #  644 # #
        645 # #  646 # #  663 # #  664 # #
        665 # #  666 # #  667 # #  670 # #
        672 # 0123456789  673 # 0123456789  675 # #  677 # #
        678 #01 #  680 # #  681 # #  682 # #
        688 # #  700 013 01234567  710 012 01234567  711 012 01234567
        730 # 01234567  747 # 01234567  748 # 01234567  750 # 01234567
        751 # 01234567  755 # 01234567  762 # 01234567  780 # 01234567
        781 # 01234567  782 # 01234567  785 # 01234567  788 # 01234567
        856 #012347 #012348  857 #147 #012348  883 #012 #  884 # #
        885 # #
    ',
    # BIB: https://www.loc.gov/marc/bibliographic/ecbdlist.html
    # Update No. 1 (October 2000) through Update No. 43 (November 2026)
    BIB => '
        010 # #  013 # #  015 # #  016 #7 #
        017 # #8  018 # #  020 # #  022 #01 #
        023 01 #  024 0123478 #01  025 # #  026 # #
        027 # #  028 0123456 0123  030 # #  031 # #
        032 # #  033 #012 #012  034 013 #01  035 # #
        036 # #  037 #23 #  038 # #  040 # #
        041 #01 #7  042 # #  043 # #  044 # #
        045 #012 #  046 #123 #  047 # #7  048 # #7
        050 #01 04  051 # #  052 #17 #  055 #01 0123456789
        060 #01 04  061 # #  066 # #  070 #01 #
        071 # #  072 # 07  074 # #  080 #01 #
        082 017 #04  083 017 #  084 # #  085 # #
        086 #01 #  088 # #  100 013 #  110 012 #
        111 012 #  130 0123456789 #  210 01 #0  222 # 0123456789
        240 01 0123456789  242 01 0123456789  243 01 0123456789  245 01 0123456789
        246 0123 #012345678  247 01 01  250 # #  251 # #
        254 # #  255 # #  256 # #  257 # #
        258 # #  260 #23 #  263 # #  264 #23 01234
        270 #12 #07  300 # #  306 # #  307 #8 #
        310 # #  321 # #  334 # #  335 # #
        336 # #  337 # #  338 # #  340 # #
        341 #01 #123  342 01 012345678  343 # #  344 # #
        345 # #  346 # #  347 # #  348 # #
        351 # #  352 # #  353 # #  355 0123458 #
        357 # #  358 # #  361 #01 #  362 01 #
        363 #01 #01  365 # #  366 # #  370 # #
        377 # #7  380 # #  381 # #  382 #0123 #01
        383 #01 #  384 #012 #  385 # #  386 # #
        387 # #  388 #12 #  400 013 01  410 012 01
        411 012 01  490 01 #  500 # #  501 # #
        502 # #  504 # #  505 0128 #0  506 #01 #
        507 # #  508 # #  510 01234 #  511 01 #
        513 # #  514 # #  515 # #  516 #8 #
        518 # #  520 #012348 #  521 #012348 #  522 #8 #
        524 #8 #  525 # #  526 08 #  530 # #
        532 0128 #  533 # #  534 # #  535 12 #
        536 # #  538 # #  540 # #  541 #01 #
        542 #01 #  544 #01 #  545 #01 #  546 # #
        547 # #  550 # #  552 # #  555 #08 #
        556 #8 #  561 #01 #  562 # #  563 # #
        565 #08 #  567 #8 #  580 # #  581 #8 #
        583 #01 #  584 # #  585 # #  586 #8 #
        588 #01 #  600 013 01234567  610 012 01234567  611 012 01234567
        630 0123456789 01234567  647 # 01234567  648 # 01234567  650 #012 01234567
        651 # 01234567  653 #012 #0123456  654 #012 #  655 #0 01234567
        656 # 7  657 # 7  658 # #  662 # #
        688 # #7  700 013 #2  710 012 #2  711 012 #2
        720 #12 #  730 0123456789 #2  740 0123456789 #2  751 # #
        752 # #  753 # #  754 # #  758 # #
        760 01 #8  762 01 #8  765 01 #8  767 01 #8
        770 01 #8  772 01 #08  773 01 #8  774 01 #8
        775 01 #8  776 01 #8  777 01 #8  780 01 01234567
        785 01 012345678  786 01 #8  787 01 #8  788 01 #8
        800 013 #  810 012 #  811 012 #  830 # 0123456789
        850 # #  852 #012345678 #012  856 #012347 #012348  857 #147 #012348
        881 # #  882 # #  883 #012 #  884 # #
        885 # #  886 012 #  887 # #
    ',
);

# Pola spoza tabeli, których mimo to nie zgłaszamy (poza polami z cyfrą 9)
my %POMIJANE_TAGI = ( AUT => { 665 => 1, 675 => 1 }, BIB => {} );

# Znane, poprawne wystąpienia znaku dolara: identyfikator + pole
my %POPRAWNY_DOLAR = map { $_ => 1 } qw( a1000001713123670 );

# ----------------------------------------------------------------------------
# Niewłaściwe znaki. Czy znak jest błędem, zależy czasem od sąsiedztwa: zob.
# poprawny_znak().
# ----------------------------------------------------------------------------

# Bajty odczytane w innym kodowaniu (Å‚ zamiast ł), znak zastępczy, znaki
# sterujące C1, znaki prywatne i niezdefiniowane
my $ZLE_KODOWANIE = qr/
    [\x{80}-\x{9F}\x{FFFD}\x{E000}-\x{F8FF}\x{FDD0}-\x{FDEF}\x{FFFE}\x{FFFF}]
  | [\x{F0000}-\x{10FFFF}]
  | \x{C3}\x{A0}
  | [\x{C3}-\x{C5}]
    [\x{A1}-\x{BF}\x{152}\x{153}\x{160}\x{161}\x{178}\x{17E}\x{192}
     \x{2C6}\x{2DC}\x{201A}\x{201E}\x{2020}-\x{2022}\x{2026}
     \x{2030}\x{2039}\x{203A}\x{20AC}\x{2122}]
/xx;    # xx: odstępy w [] są pomijane
my $KONTROLNY   = qr/[\x00-\x1E\x7F]/;    # bez separatora podpól
my $KIERUNEK    = qr/[\x{61C}\x{200E}\x{200F}\x{202A}-\x{202E}\x{2066}-\x{2069}]/;
my $NIEWIDOCZNY = qr/
    $KIERUNEK
  | [\x{AD}\x{34F}\x{180E}\x{200B}-\x{200D}\x{2028}\x{2029}\x{2060}-\x{2065}]
  | [\x{206A}-\x{206F}\x{FEFF}\x{FFF9}-\x{FFFB}\x{E0000}-\x{E007F}]
/x;
my $SPACJA = qr/[\x{A0}\x{1680}\x{2000}-\x{200A}\x{202F}\x{205F}\x{3000}]/;

# Nazwa błędu i znaki, których dotyczy
my @ZLE_ZNAKI = (
    [ 'błędne kodowanie znaków', $ZLE_KODOWANIE ],
    [ 'znak kontrolny',          $KONTROLNY ],
    [ 'znak niewidoczny',        $NIEWIDOCZNY ],
    [ 'nietypowa spacja',        $SPACJA ],
);
my %INFO_ZNAKI = map { $_->[0] => 1 } @ZLE_ZNAKI;
my $ZLY_ZNAK = qr/$ZLE_KODOWANIE|$KONTROLNY|$NIEWIDOCZNY|$SPACJA/;

# Szybki filtr na surowych bajtach: rekord, dla którego zwraca fałsz, nie ma
# niewłaściwych znaków. Przepuszcza też trochę poprawnych. Osobne proste testy
# są kilkanaście razy szybsze niż jedno wyrażenie z alternatywami.
my $RZADKIE = qr/
    \xC2[\x80-\xA0\xAD] | \xCD\x8F | \xD8\x9C | \xE1(?:\x9A\x80|\xA0\x8E)
  | \xE3\x80\x80
  | \xEF(?:[\x80-\xA3]|\xB7[\x90-\xAF]|\xBB\xBF|\xBF[\xB9-\xBF])
/xx;

sub moze_zly ($surowy) {
    return 1 if $surowy =~ tr/\x00-\x1C\x7F\xEE\xF3-\xFF//;
    return 1 if $surowy =~ /\xC3[\x83-\x85]/;
    return 1 if $surowy =~ /\xE2\x80[\x80-\x8F\xA8-\xAF]/;
    return 1 if $surowy =~ /\xE2\x81[\x9F-\xAF]/;
    return $surowy =~ tr/\xC2\xCD\xD8\xE1\xE3\xEF// && $surowy =~ $RZADKIE;
}

# ----------------------------------------------------------------------------
# Identyfikatory zewnętrzne
# ----------------------------------------------------------------------------

# Prawie wszystkie pola 024 w AUT; szybki test przed dokładną analizą
my $TYPOWY_VIAF = qr{^..\x1Fahttps?://viaf\.org/viaf/([0-9]+)\x1F2viaf\z};

# undef, gdy pole 024 nie zawiera ORCID; inaczej { numer } albo { blad }
sub orcid ($p) {
    my ( $a, $zrodlo ) = map { podpole( $p, $_ ) // '' } qw( a 2 );
    $a =~ s/[\x{2010}-\x{2015}\x{2212}]/-/g;
    $a =~ s/[\s\x{200B}-\x{200F}\x{202A}-\x{202E}\x{2060}\x{FEFF}]//g;
    return undef if $a =~ m{viaf\.org/\D*[0-9]+\z|isni\.org|issn}i;
    return undef if $zrodlo =~ /isni|issn/i && $a !~ /orcid/i;
    return undef
      unless $zrodlo =~ /orc|ocid|orid/i
      || $a =~ /orcid|[0-9]{4}-[0-9]{4}-[0-9]{3}/i;

    my ($n) = $a =~ /(?<![0-9])([0-9]{4}-?[0-9]{4}-?[0-9]{4}-?[0-9]{3}[0-9Xx])(?![0-9A-Za-z])/
      or return { blad => 'zły format' };
    $n = uc $n =~ tr/-//dr;
    return { blad => 'zła cyfra kontrolna' } unless cyfra_kontrolna_ok($n);

    # Numery przyznawane przez ORCID; reszta zakresu należy do ISNI
    return { blad => 'numer spoza zakresu ORCID' }
      unless $n ge '0000000150000007' && $n le '0000000350000001'
      || $n ge '0009000000000000' && $n le '0009001000000000';
    return { numer => join '-', unpack '(a4)4', $n };
}

# ISO 7064 MOD 11-2 (ORCID, ISNI); 16 znaków bez łączników
sub cyfra_kontrolna_ok ($n) {
    my $s = 0;
    $s = ( $s + $_ ) * 2 for split //, substr( $n, 0, 15 );
    my $k = ( 12 - $s % 11 ) % 11;
    return substr( $n, 15 ) eq ( $k == 10 ? 'X' : $k );
}

# Różne poprawne ORCID rekordu
sub orcidy ($r) {
    my %n;
    for my $p ( @{ $r->{pola}{'024'} // [] } ) {
        my $o = orcid($p) or next;
        $n{ $o->{numer} } = 1 if $o->{numer};
    }
    return sort keys %n;
}

# Identyfikatory do porównania z innymi rekordami: [ rodzaj, wartość, tag ]
sub identyfikatory ($r) {
    my @i = map { [ 'ORCID', $_, '024' ] } orcidy($r);
    for my $p ( @{ $r->{pola}{'024'} // [] } ) {
        if ( $p->[1] =~ $TYPOWY_VIAF ) { push @i, [ 'VIAF', $1, '024' ]; next }
        my ( $a, $zrodlo ) = map { podpole( $p, $_ ) // '' } qw( a 2 );
        if ( $a =~ m{viaf\.org/\D*([0-9]+)}i ) { push @i, [ 'VIAF', $1, '024' ] }
        elsif ( "$a $zrodlo" =~ /isni/i && $a =~ tr/ -//dr =~ /([0-9]{15}[0-9X])/i ) {
            push @i, [ 'ISNI', uc $1, '024' ];
        }
        elsif ( "$a $zrodlo" =~ /wikidata/i && $a =~ /(Q[0-9]+)/ ) {
            push @i, [ 'Wikidata', $1, '024' ];
        }
    }
    for my $tag (qw( 020 022 )) {
        for my $p ( @{ $r->{pola}{$tag} // [] } ) {
            push @i, [ 'ISSN', uc "$1-$2", $tag ]
              if ( podpole( $p, 'a' ) // '' ) =~ /(?<![0-9])([0-9]{4})-?([0-9]{3}[0-9Xx])(?![0-9])/;
        }
    }
    for my $p ( @{ $r->{pola}{'035'} // [] } ) {
        push @i, [ '035', lc $1, '035' ]
          if $p->[1] =~ /\x1Fa(a[0-9]+x?)(?:\x1F|\z)/i;
    }
    return @i;
}

# Imiona i nazwiska z 100 i 400: lista list wyrazów bez znaków diakrytycznych
sub nazwiska ($r) {
    my @n;
    for my $p ( map { @{ $r->{pola}{$_} // [] } } 100, 400 ) {
        my $a = lc NFD( podpole( $p, 'a' ) // '' );
        $a =~ s/\p{M}|['’‘`]//g;
        $a =~ tr/łøđı/lodi/;
        my @w = grep { length > 1 } split /[^\p{L}]+/, $a;
        push @n, \@w if @w;
    }
    return \@n;
}

sub odleglosc ( $x, $y ) {
    my @p = 0 .. length $y;
    for my $i ( 1 .. length $x ) {
        my @c = ($i);
        for my $j ( 1 .. length $y ) {
            my $m = $p[ $j - 1 ] + ( substr( $x, $i - 1, 1 ) ne substr( $y, $j - 1, 1 ) );
            for my $k ( $p[$j] + 1, $c[ $j - 1 ] + 1 ) { $m = $k if $k < $m }
            push @c, $m;
        }
        @p = @c;
    }
    return $p[-1];
}

# Ile wyrazów wspólnych, z tolerancją na literówki i inną transkrypcję
sub wspolne_wyrazy ( $x, $y ) {
    my @y   = @$y;
    my $ile = 0;
    for my $a (@$x) {
        for my $j ( 0 .. $#y ) {
            my $b = $y[$j];
            next unless $a eq $b
              || length $a >= 5 && length $b >= 5 && odleglosc( $a, $b ) <= ( length $a >= 8 ? 2 : 1 );
            $ile++;
            splice @y, $j, 1;
            last;
        }
    }
    return $ile;
}

# Wskazówka, czy rekordy z tym samym ORCID to dublety jednej osoby
sub ocena_grupy (@r) {
    return 'numer w wielu rekordach' if @r >= 4;
    my @n   = map { nazwiska($_) } @r;
    my $min = 2;
    for my $i ( 0 .. $#n ) {
        for my $j ( $i + 1 .. $#n ) {
            my $m = 0;
            for my $x ( @{ $n[$i] } ) {
                for my $y ( @{ $n[$j] } ) {
                    my $w = wspolne_wyrazy( $x, $y );
                    $m = $w if $w > $m;
                }
            }
            $min = $m if $m < $min;
        }
    }
    my %urodzony;
    for my $r (@r) {
        my ($p) = @{ $r->{pola}{100} // [] } or next;
        $urodzony{$1} = 1 if ( podpole( $p, 'd' ) // '' ) =~ /([0-9]{4})/;
    }
    return 'różne osoby' if $min == 0;
    return 'niejasne'    if $min == 1 || keys %urodzony > 1;
    return 'prawdopodobny dublet';
}

# ----------------------------------------------------------------------------
# Lista kontroli
#
# Każda dostaje rekord i zwraca listę: [ pole, podpole, info, szczegóły, tsv ].
# "_" w miejscu podpola oznacza całe pole. Prawdziwe "tsv" oznacza, że błąd
# trafia tylko do pliku, nigdy do bazy. Info może mieć do 32 znaków, a te,
# które trafiają do bazy, trzeba też dopisać do %INFO_BAZY i do aplikacji.
# ----------------------------------------------------------------------------

my %KONTROLE = (
    AUT => [
        \&k_struktura,  \&k_identyfikator, \&k_tagi,
        \&k_puste_pole, \&k_dolar,         \&k_dlugosc_008,
        \&k_znaki,     \&k_aut_100,       \&k_wskazniki,
        \&k_aut_024,
    ],
    BIB => [
        \&k_struktura,  \&k_identyfikator, \&k_tagi,
        \&k_puste_pole, \&k_dolar,         \&k_dlugosc_008,
        \&k_znaki,     \&k_bib_osoby,    \&k_bib_rok,
        \&k_wskazniki,
    ],
);

# Rekordy spoza BN (a0, b0) z 008 o złej długości: tylko pola 100 i 700 oraz
# identyfikatory (024)
my %KONTROLE_OSOBY = (
    AUT => [ \&k_struktura, \&k_identyfikator, \&k_dlugosc_008, \&k_aut_100, \&k_aut_024 ],
    BIB => [ \&k_struktura, \&k_identyfikator, \&k_dlugosc_008, \&k_bib_osoby ],
);

# Tylko wpisy z tymi informacjami skrypt może sam zamknąć (donedate)
my %INFO_BAZY = (
    AUT => {
        map { $_ => 1 } (
            'tag spoza MARC',
            'wielokrotne niepowtarzalne',
            'pole bez alfanumerycznych',
            'dolar w podpolu',
            'błędne kodowanie znaków',
            'znak kontrolny',
            'znak niewidoczny',
            'nietypowa spacja',
            'cyfry w 100$a',
            'cyfry w 100$c',
            'brak cyfr w 100$d',
            'urodzony po śmierci',
            'długość 008',
            'błędny ORCID',
            'powtórzony ORCID',
            'kilka ORCID w rekordzie',
            'ORCID poza hasłem osobowym',
        )
    },
    BIB => {
        map { $_ => 1 } (
            'tag spoza MARC',
            'wielokrotne niepowtarzalne',
            'pole bez alfanumerycznych',
            'dolar w podpolu',
            'błędne kodowanie znaków',
            'znak kontrolny',
            'znak niewidoczny',
            'nietypowa spacja',
            'urodzony po śmierci',
            'brak wymaganego podpola',
            'wielokrotne podpole',
            'utworzony przed rokiem wydania',
            'długość 008',
        )
    },
);

# Te błędy trafiają do bazy także z rekordów a0, bez opcji --a0b0
my %TAKZE_A0 = map { $_ => 1 } (
    'błędny ORCID',
    'powtórzony ORCID',
    'kilka ORCID w rekordzie',
    'ORCID poza hasłem osobowym',
);

# Identyfikatory porównywane między rekordami (powtorzone()): nazwa błędu.
# Do bazy trafia tylko ORCID: ISSN bywa wspólny dla serii i podserii.
my %POWTORZONE = (
    ORCID    => 'powtórzony ORCID',
    VIAF     => 'powtórzony VIAF',
    ISNI     => 'powtórzony ISNI',
    Wikidata => 'powtórzony Wikidata',
    ISSN     => 'powtórzony ISSN',
    '035'    => 'powtórzony dawny numer',
);

sub k_struktura ($r) {
    return map { [ '', '_', 'uszkodzony rekord', $_, 1 ] } @{ $r->{problemy} };
}

sub k_identyfikator ($r) {
    return () if $r->{f001} =~ /^(?:$r->{litera})[01][0-9]+\z/;
    return [ '001', '_', 'nietypowy identyfikator', ">>$r->{f001}<<", 1 ];
}

sub k_tagi ($r) {
    my $typ = $r->{typ};
    my @b;
    for my $tag ( sort keys %{ $r->{pola} } ) {
        my $ile = @{ $r->{pola}{$tag} };
        if ( $tag !~ /^[0-9]{3}$/ ) {
            push @b, [ $tag, '_', 'tag spoza MARC', "nie trzy cyfry: '$tag'" ];
            next;
        }
        next if $tag =~ /9/ || $POMIJANE_TAGI{$typ}{$tag};
        my $rnr = $RNR{$typ}{$tag};
        if ( !$rnr ) {
            push @b, [ $tag, '_', 'tag spoza MARC', "wystąpienia: $ile" ];
        }
        elsif ( $rnr == 1 && $ile > 1 ) {
            push @b,
              [ $tag, '_', 'wielokrotne niepowtarzalne', "wystąpienia: $ile" ];
        }
    }
    return @b;
}

sub k_wskazniki ($r) {
    return () unless $r->{bn};    # rekordy spoza BN: miliony błędów 6XX, pomijane
    my $tab = $WSKAZNIKI{ $r->{typ} };
    my @b;
    for my $p ( @{ $r->{lista} } ) {
        my ( $tag, $v ) = @$p;
        next if kontrolne($p) || $tag =~ /9/;
        my $dozw = $tab->{$tag} or next;
        my @ind = split //, substr( $v, 0, 2 );
        my @zle;
        if ( length($v) < 2 || substr( $v, 0, 2 ) =~ /\x1F/ ) {
            @zle = ('brak wskaźników');
        }
        else {
            for my $i ( 0, 1 ) {
                next if index( $dozw->[$i], $ind[$i] ) >= 0;
                push @zle, sprintf "ind%d '%s' (dozwolone: %s)", $i + 1, $ind[$i] eq ' ' ? '#' : $ind[$i], $dozw->[$i] =~ tr/ /#/r;
            }
        }
        # Na razie tylko do TSV (ostatni element = 1): do bazy po decyzji
        push @b, [ $tag, '_', 'błędny wskaźnik', join( '; ', @zle ), 1 ] if @zle;
    }
    return @b;
}

sub k_puste_pole ($r) {
    my @b;
    for my $p ( @{ $r->{lista} } ) {
        my ( $tag, $v ) = @$p;
        next if kontrolne($p) ? $v =~ /\w/ : $v =~ /\x1F.[^\x1F]*\w/s;
        push @b, [ $tag, '_', 'pole bez alfanumerycznych', tekst($p) ];
    }
    return @b;
}

sub k_dolar ($r) {
    my @b;
    for my $p ( @{ $r->{lista} } ) {
        next if index( $p->[1], ' $' ) < 0 || kontrolne($p);
        next if $POPRAWNY_DOLAR{ $r->{id} . $p->[0] };
        for my $sf ( podpola($p) ) {
            push @b, [ $p->[0], $sf->[0], 'dolar w podpolu', $sf->[1] ]
              if $sf->[1] =~ / \$[0-9a-z] /;
        }
    }
    return @b;
}

# Wskaźniki i kody podpól są zgłaszane z "_" w miejscu podpola. Pola lokalne
# (9XX) trafiają tylko do TSV.
sub k_znaki ($r) {
    return () unless $r->{moze_zly};
    my @b;
    for my $p ( @{ $r->{lista} } ) {
        my $tag = $p->[0];
        next unless $p->[1] =~ $ZLY_ZNAK;

        my @czesci = [ '_', $p->[1] ];
        if ( !kontrolne($p) ) {
            my ($wsk) = split /\x1F/, $p->[1], 2;
            @czesci = (
                [ '_', $wsk // '' ],
                map { $_->[0] =~ $ZLY_ZNAK ? [ '_', "$_->[0]$_->[1]" ] : $_ }
                  podpola($p)
            );
        }
        for my $cz (@czesci) {
            my %kody;
            my $tekst = zamien_znaki( $cz->[1],
                sub ( $znak, $info ) {
                    $kody{$info}{$_} = 1 for kody($znak);
                    return oznaczenie($znak);
                } );
            for my $z (@ZLE_ZNAKI) {
                my ($info) = @$z;
                my $k = $kody{$info} or next;
                push @b,
                  [
                    $tag, $cz->[0], $info,
                    join( ' ', sort keys %$k ) . ": $tekst",
                    $tag =~ /^9/ ? 1 : 0
                  ];
            }
        }
    }
    return @b;
}

# Eksport data.bn.org.pl dokłada w części rekordów spację na końcu 008,
# której w Almie nie ma: 41 znaków ze spacją na końcu to poprawne 008
sub f008_ok ($f008) {
    return length($f008) == 40 || length($f008) == 41 && $f008 =~ / \z/;
}

sub k_dlugosc_008 ($r) {
    my $dl = length $r->{f008};
    return () if f008_ok( $r->{f008} );
    return [ '008', '_', 'długość 008', "$dl >>$r->{f008}<<" ];
}

sub k_aut_100 ($r) {
    my ($p) = @{ $r->{pola}{100} // [] } or return ();
    my ( $a, $c, $d ) = map { podpole( $p, $_ ) // '' } qw( a c d );
    my @b;
    push @b, [ 100, 'a', 'cyfry w 100$a', $a ] if $a =~ /\(.*\d\d\d+.*\)/;
    push @b, [ 100, 'c', 'cyfry w 100$c', $c ] if $c =~ /\d\d\d/;
    push @b, [ 100, 'd', 'brak cyfr w 100$d',   $d ] if $d ne '' && $d !~ /\d/;
    push @b, [ 100, 'd', 'urodzony po śmierci', $d ] if odwrocone_daty($d);
    return @b;
}

# Identyfikatory zewnętrzne w 024. ORCID jest rozpoznawany po treści, bo $2
# bywa błędne. Powtórzenia między rekordami znajduje powtorzone().
sub k_aut_024 ($r) {
    my ( @b, %numery, $jest );
    for my $p ( @{ $r->{pola}{'024'} // [] } ) {
        next if $p->[1] =~ $TYPOWY_VIAF;
        my ( $a, $zrodlo ) = map { podpole( $p, $_ ) // '' } qw( a 2 );
        my $kod;
        if ( my $o = orcid($p) ) {
            $jest = 1;
            $kod  = 'orcid';
            if ( $o->{blad} ) {
                push @b, [ '024', 'a', 'błędny ORCID', "$o->{blad}: $a" ];
            }
            else {
                $numery{ $o->{numer} } = 1;
                push @b, [ '024', 'a', 'nietypowy zapis ORCID', $a, 1 ]
                  if $a ne "https://orcid.org/$o->{numer}";
            }
        }
        elsif ( $a =~ /viaf\.org/i )    { $kod = 'viaf' }
        elsif ( $a =~ /isni\.org/i )    { $kod = 'isni' }
        elsif ( $a =~ /wikidata\.org/i ) { $kod = 'wikidata' }
        push @b, [ '024', '2', 'błędne źródło w 024$2', "'$zrodlo' zamiast '$kod': $a", 1 ]
          if $kod && $zrodlo ne $kod;
    }
    push @b, [ '024', 'a', 'kilka ORCID w rekordzie', join ', ', sort keys %numery ]
      if keys %numery > 1;
    push @b, [ '024', 'a', 'ORCID poza hasłem osobowym', haslo($r) ]
      if $jest && !$r->{pola}{100};
    return @b;
}

sub k_bib_osoby ($r) {
    my @b;
    for my $tag ( 100, 700 ) {
        for my $p ( @{ $r->{pola}{$tag} // [] } ) {
            my %ile;
            $ile{ $_->[0] }++ for podpola($p);
            my $d = podpole( $p, 'd' ) // '';
            push @b, [ $tag, 'd', 'urodzony po śmierci', $d ]
              if odwrocone_daty($d);
            push @b, [ $tag, 'a', 'brak wymaganego podpola', tekst($p) ]
              unless $ile{a};
            push @b, [ $tag, $_, 'wielokrotne podpole', tekst($p) ]
              for grep { ( $ile{$_} // 0 ) > 1 } qw( a b d );
        }
    }
    return @b;
}

sub k_bib_rok ($r) {
    my $f008 = $r->{f008};
    return () unless $f008 =~ /^(\d\d)\d{4}/;
    my $utworzony = rok_czterocyfrowy($1);

    my @z;
    push @z, [ '008', '_', $1 ] if $f008 =~ /^.{7}(\d{4})/;
    if ( my ($p) = @{ $r->{pola}{260} // [] } ) {
        my $c = podpole( $p, 'c' ) // '';
        push @z, [ '260', 'c', $1 ] if $c =~ /(?<!\d)(1[4-9]\d\d|20\d\d)(?!\d)/;
    }
    for my $z (@z) {
        my ( $tag, $kod, $wydany ) = @$z;
        next if $wydany == 9999 || $wydany - $utworzony < $opcje{roznica};
        return [
            $tag, $kod, 'utworzony przed rokiem wydania',
            "$utworzony vs $wydany", $wydany < $opcje{'od-roku'}
        ];
    }
    return ();
}

# ----------------------------------------------------------------------------
# Funkcje pomocnicze kontroli
# ----------------------------------------------------------------------------

# { tag => [ ind1, ind2 ] }, w wartościach spacja zamiast #
sub wskazniki (%t) {
    my %w;
    for my $typ ( keys %t ) {
        my @x = split ' ', $t{$typ};
        while ( my ( $tag, $i1, $i2 ) = splice @x, 0, 3 ) {
            $w{$typ}{$tag} = [ map { tr/#/ /r } $i1, $i2 ];
        }
    }
    return %w;
}

sub tabela (%t) {
    return {
        ( map { $_ => 1 } split ' ', $t{niepowtarzalne} ),
        ( map { $_ => 2 } split ' ', $t{powtarzalne} ),
    };
}

# Zastępuje każdy niewłaściwy znak wynikiem $zamiana->( znak, nazwa błędu )
sub zamien_znaki ( $t, $zamiana ) {
    return $t unless $t =~ $ZLY_ZNAK;
    my ( $wynik, $od ) = ( '', 0 );
    while ( $t =~ /$ZLY_ZNAK/g ) {
        my ( $poczatek, $koniec ) = ( $-[0], $+[0] );
        my $znak = substr $t, $poczatek, $koniec - $poczatek;
        next if poprawny_znak( $t, $poczatek, $znak );
        my ($info) = map { $_->[0] } grep { $znak =~ /^$_->[1]\z/ } @ZLE_ZNAKI;
        $wynik .= substr( $t, $od, $poczatek - $od ) . $zamiana->( $znak, $info );
        $od = $koniec;
    }
    return $wynik . substr( $t, $od );
}

sub poprawny_znak ( $t, $poz, $znak ) {
    my $przed = substr $t, 0, $poz;
    my $po    = substr $t, $poz + length $znak;

    # Początek i koniec części pomijanej przy sortowaniu (MARC 21)
    return $po =~ /^[^\x{98}\x{9C}]+\x{9C}/     if $znak eq "\x{98}";
    return $przed =~ /\x{98}[^\x{98}\x{9C}]+\z/ if $znak eq "\x{9C}";

    # Kierunek pisma przy tekście hebrajskim, arabskim itp.
    return $t =~ /(?!$KIERUNEK)[\p{Bidi_Class: R}\p{Bidi_Class: AL}]/
      if $znak =~ $KIERUNEK;

    # Łączenie liter w pismach, które tego wymagają, i złożone emoji
    return $przed =~ /[\p{Arabic}\p{Syriac}\p{Mongolian}\p{Devanagari}\p{Bengali}
        \p{Gurmukhi}\p{Gujarati}\p{Oriya}\p{Tamil}\p{Telugu}\p{Kannada}
        \p{Malayalam}\p{Sinhala}\p{Extended_Pictographic}\x{FE0F}]\p{M}*\z/xx
      if $znak =~ /[\x{200C}\x{200D}]/;

    # Granice wyrazów w pismach bez spacji
    return $przed =~ /[\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}\p{Tibetan}]\z/
      if $znak eq "\x{200B}";
    return $t =~ /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]/
      if $znak eq "\x{3000}";
    return 0;
}

sub kody ($znak) {
    return map { sprintf 'U+%04X', ord } split //, $znak;
}

# Źle odczytane litery są widoczne, więc zostają bez zmian
sub oznaczenie ($znak) {
    return $znak if length $znak > 1;
    return '[' . ( kody($znak) )[0] . ']';
}

# Do kolumn w bazie i TSV: bez znaków kontrolnych i niewidocznych
sub oczysc ($t) {
    return zamien_znaki( $t,
        sub ( $znak, $info ) {
            return $znak if $info eq 'błędne kodowanie znaków';
            return $znak =~ /[\s\x{2028}\x{2029}]/ ? ' ' : '';
        } );
}

sub rok_czterocyfrowy ($rr) {
    my $max = strftime( '%y', localtime ) + 1;
    return $rr > $max ? 1900 + $rr : 2000 + $rr;
}

sub odwrocone_daty ($d) {
    return 0 if $d =~ /p\.\s*n\.\s*e/;
    return 1 if $d =~ /(\d{4}).*-.*(\d{4})/ && $1 > $2;
    return 1
      if $d =~ /(\d+)-(\d+)/ && length($1) == length($2) && $1 > $2;
    return 0;
}

# ----------------------------------------------------------------------------
# Rekord ISO 2709
# Pole to [ tag, treść, podpola ]; podpola są rozdzielane dopiero w razie potrzeby
# ----------------------------------------------------------------------------

sub kontrolne ($p) { return $p->[0] =~ /^00[0-9]$/ }

sub podpola ($p) {
    $p->[2] //= do {
        my ( undef, @sf ) = split /\x1F/, $p->[1];
        [ map { [ substr( $_, 0, 1 ), substr( $_, 1 ) ] } grep { length } @sf ];
    };
    return @{ $p->[2] };
}

sub podpole ( $p, $kod ) {
    for my $sf ( podpola($p) ) {
        return $sf->[1] if $sf->[0] eq $kod;
    }
    return undef;
}

sub tekst ($p) {
    return $p->[1] if kontrolne($p);
    return join ' ', map { $_->[1] } podpola($p);
}

# Zwraca undef dla rekordów spoza zakresu (001 inne niż a1... i b1...)
sub czytaj_rekord ( $surowy, $typ ) {
    my ( @lista, @problemy );
    my $dl   = length $surowy;
    my $baza = $dl >= 26 ? substr( $surowy, 12, 5 ) : '';
    my $kat  = $baza =~ /^[0-9]{5}$/ ? $baza - 25 : -1;

    if ( $kat < 0 || $kat % 12 || $baza > $dl ) {

        # Bez katalogu nie znamy tagów; identyfikator jest pierwszym polem
        my ($id) = $surowy =~ /\x1E([ab][0-9]+)\x1E/;
        return undef unless defined $id;
        my $r =
          rekord( $typ, '', [ [ '001', $id ] ], ['nieczytelny katalog'] );
        $r->{niepewny} = 1;
        return $r;
    }

    my @kat = unpack '(a3 a4 a5)*', substr( $surowy, 24, $kat );

    for ( my $i = 0 ; $i < @kat ; $i += 3 ) {
        next unless $kat[$i] eq '001';
        last unless "$kat[$i+1]$kat[$i+2]" =~ /^[0-9]{9}$/;
        last if $baza + $kat[ $i + 2 ] + 2 > $dl;
        return undef
          if substr( $surowy, $baza + $kat[ $i + 2 ], 2 ) !~ /^[ab][0-9]/;
        last;
    }

    my $zepsuty = 0;
    for ( my $i = 0 ; $i < @kat ; $i += 3 ) {
        my ( $tag, $ile, $od ) = @kat[ $i .. $i + 2 ];
        if (   "$ile$od" !~ /^[0-9]{9}$/
            || $ile < 1
            || $baza + $od + $ile > $dl
            || substr( $surowy, $baza + $od + $ile - 1, 1 ) ne "\x1E" )
        {
            $zepsuty = 1;
            last;
        }
        push @lista, [ $tag, substr( $surowy, $baza + $od, $ile - 1 ) ];
    }

    # Złe długości lub pozycje: pola można jeszcze rozdzielić po separatorach.
    # Dzieje się tak, gdy pole ma ponad 9999 bajtów. Dalsze tagi w katalogu są
    # wtedy w zrzutach BN przekłamane (np. 665 zamiast 655), więc wyniki dla
    # takiego rekordu trafiają tylko do TSV.
    if ($zepsuty) {
        my @tresc = split /\x1E/, substr( $surowy, $baza ), -1;
        pop @tresc;
        @lista = ();
        if ( @tresc == @kat / 3 ) {
            push @problemy, 'błędne pozycje pól w katalogu';
            @lista = map { [ $kat[ 3 * $_ ], $tresc[$_] ] } 0 .. $#tresc;
        }
        else {
            push @problemy, 'liczba pól niezgodna z katalogiem';
            my ($id) = ( $tresc[0] // '' ) =~ /^([ab][0-9]+)$/;
            return undef unless defined $id;
            @lista = ( [ '001', $id ] );
        }
    }

    # utf8::decode jest szybkie, ale przepuszcza surogaty i kody > U+10FFFF.
    # Błędne bajty zostają jako U+FFFD, które zgłasza k_znaki.
    my $moze_zly = moze_zly($surowy) || @problemy;
    my $scisle = $surowy =~ /\xED[\xA0-\xBF]|\xF4[\x90-\xBF]|[\xF5-\xFF]/;
    for my $p (@lista) {
        for my $i ( 0, 1 ) {
            next if !$scisle && utf8::decode( $p->[$i] );
            my $bajty = '';
            $p->[$i] = decode( 'UTF-8', $p->[$i],
                sub (@b) { $bajty .= sprintf ' %02X', $_ for @b; "\x{FFFD}" } );
            next unless $bajty;
            push @problemy, "błędne UTF-8 w polu $p->[0]:$bajty";
            $moze_zly = 1;
        }
    }
    my $r = rekord( $typ, substr( $surowy, 0, 24 ), \@lista, \@problemy,
        $moze_zly );
    $r->{niepewny} = $zepsuty if $r;
    return $r;
}

sub rekord ( $typ, $etykieta, $lista, $problemy, $moze_zly = 0 ) {
    my %pola;
    push @{ $pola{ $_->[0] } }, $_ for @$lista;
    my $f001 = exists $pola{'001'} ? $pola{'001'}[0][1] : '';
    return undef unless $f001 =~ /^[ab][0-9]/;
    my $id = $f001 =~ s/\s+\z//r;    # zdarza się znak nowej linii na końcu

    my $r = {
        typ      => $typ,
        litera   => lc substr( $typ, 0, 1 ),
        id       => $id,
        f001     => $f001,
        etykieta => $etykieta,
        lista    => $lista,
        pola     => \%pola,
        problemy => $problemy,
        moze_zly => $moze_zly,
    };
    for my $tag (qw( 008 009 )) {
        $r->{"f$tag"} = $pola{$tag} ? $pola{$tag}[0][1] : '';
    }
    $r->{f009} =~ s/^\s+|\s+\z//g;
    $r->{enter}  = $r->{f008} =~ /^([0-9]{6})/ ? $1 : 'RRMMDD';

    # Rekordy BN (a1, b1) zawsze wszystkimi kontrolami. Pozostałe (a0, b0)
    # wszystkimi przy 008 o długości 40, inaczej tylko pola 100 i 700; ich
    # błędy trafiają do bazy dopiero z opcją --a0b0.
    $r->{bn}      = $id =~ /^[ab]1/ ? 1 : 0;
    $r->{zakres}  = $r->{bn} || f008_ok( $r->{f008} ) ? 'wszystkie' : 'osoby';
    $r->{tworca} = tworca($r);
    return $r;
}

sub tworca ($r) {
    my %sf;
    for my $p ( @{ $r->{pola}{'040'} // [] } ) {
        $sf{ $_->[0] } = $_->[1] for grep { $_->[1] ne '' } podpola($p);
    }
    my $t = $sf{c} // $sf{a} // 'Brak040ac';
    $t = oczysc($t) if $r->{moze_zly};
    $t =~ s{/.*}{}s;
    $t =~ s/^\s+|\s+\z//g;
    return substr( $t, 0, 16 );
}

sub haslo ($r) {
    my $h;
    if ( $r->{typ} eq 'AUT' ) {
        my ($p) = grep { $_->[0] =~ /^1[0-9][0-9]$/ } @{ $r->{lista} };
        $h = tekst($p) if $p;
    }
    elsif ( $r->{pola}{245} ) {
        $h = tekst( $r->{pola}{245}[0] );
    }
    return substr( oczysc( $h // "BrakHaslaW$r->{id}" ), 0, 128 );
}

# XML dla aplikacji, która czyta go przez MARC::Record->new_from_xml. Tagi,
# których ta funkcja nie przyjmie, są zamieniane na 999. $oznacz: niewłaściwe
# znaki są zapisane jako [U+200B], bo inaczej nie byłoby ich widać.
sub xml ( $r, $oznacz = 0 ) {
    my $xml_tekst = sub ($t) {
        $t = zamien_znaki( $t, sub ( $znak, $info ) { oznaczenie($znak) } )
          if $oznacz;
        return xml_tekst($t);
    };
    my $rec = MARC::Record->new;
    my $ldr = length $r->{etykieta} == 24 ? $r->{etykieta} : ' ' x 24;
    substr( $ldr, 9, 1 ) = 'a';
    $rec->leader( xml_tekst($ldr) );

    for my $p ( @{ $r->{lista} } ) {
        if ( kontrolne($p) ) {
            $rec->append_fields(
                MARC::Field->new( $p->[0], $xml_tekst->( $p->[1] ) ) );
            next;
        }
        my $tag = $p->[0] =~ /^[0-9]{3}$/ ? $p->[0] : '999';
        my ($wsk) = split /\x1F/, $p->[1], 2;
        $wsk = substr( ( $wsk // '' ) . '  ', 0, 2 );
        $wsk =~ s/[^0-9a-z ]/ /g;
        my @sf = map { ( $_->[0], $xml_tekst->( $_->[1] ) ) }
          grep { $_->[0] =~ /^[!-~]$/ } podpola($p);
        @sf = ( a => $xml_tekst->( $p->[1] ) ) unless @sf;
        $rec->append_fields(
            MARC::Field->new( $tag, split( //, $wsk ), @sf ) );
    }
    return $rec->as_xml;
}

sub xml_tekst ($t) {
    $t =~ s/[^\x09\x0A\x0D\x20-\x{D7FF}\x{E000}-\x{FFFD}\x{10000}-\x{10FFFF}]//g;
    return $t;
}

# ----------------------------------------------------------------------------
# Analiza równoległa
# ----------------------------------------------------------------------------

sub sprawdz ($r) {
    my ( @b, %bylo );
    my $kontrole = ( $r->{zakres} // 'wszystkie' ) eq 'osoby' ? \%KONTROLE_OSOBY : \%KONTROLE;
    my $spoza_bn = !( $r->{bn} // 1 ) && !$opcje{a0b0};
    for my $kontrola ( @{ $kontrole->{ $r->{typ} } } ) {
        for my $b ( $kontrola->($r) ) {
            my $klucz = klucz( $r->{id}, @$b[ 0 .. 2 ] );
            next if $b->[2] ne 'uszkodzony rekord' && $bylo{$klucz}++;
            push @b,
              [
                $klucz, @$b[ 0 .. 3 ],
                $b->[4] || $r->{niepewny} || $spoza_bn && !$TAKZE_A0{ $b->[2] } ? 1 : 0
              ];
        }
    }
    return @b;
}

# Długości jak w kolumnach tabeli dbn
sub klucz ( $id, $tag, $kod, $info ) {
    return join "\t", substr( $id, 0, 16 ), substr( $tag, 0, 3 ),
      substr( $kod, 0, 1 ), substr( $info, 0, 32 );
}

sub dni_karencji () {
    my $t = time;
    my @lt = localtime $t;
    return { map { strftime( '%y%m%d', 0, 0, 12, $lt[3] - $_, $lt[4], $lt[5] ) => 1 }
          0 .. $opcje{karencja} - 1 };
}

# Dzieli plik na zakresy bajtów. Rekord należy do procesu, w którego zakresie
# się zaczyna. Wyniki cząstkowe: $tmp/{bledy,lista,wstaw,wbazie,ident}.N
sub analizuj ( $plik, $typ, $tmp, $wpisy, $procesy ) {
    my $rozmiar = -s $plik or die "Pusty plik: $plik\n";
    my %proc;
    for my $n ( 0 .. $procesy - 1 ) {
        my $od  = int( $rozmiar * $n / $procesy );
        my $do  = int( $rozmiar * ( $n + 1 ) / $procesy );
        my $pid = fork() // die "fork: $!\n";
        if ( !$pid ) {
            my $ok = eval {
                analizuj_zakres( $plik, $typ, "$tmp/%s.$n", $wpisy, $od, $do,
                    limit_procesu( $n, $procesy ) );
                1;
            };
            print STDERR "Proces $n: $@" unless $ok;
            STDOUT->flush;
            POSIX::_exit( $ok ? 0 : 1 );
        }
        $proc{$pid} = $n;
    }
    my @zle;
    while (%proc) {
        my $pid = waitpid( -1, 0 );
        last if $pid < 0;
        my $status = $?;
        my $n      = delete $proc{$pid} // next;
        push @zle, $n if $status;
    }
    die "Błąd w procesach: @zle. Przerywam przed zapisem do bazy.\n" if @zle;

    my %licz;
    for my $n ( 0 .. $procesy - 1 ) {
        open my $f, '<', "$tmp/licz.$n" or die "licz.$n: $!\n";
        while ( my $l = <$f> ) {
            chomp $l;
            my ( $co, $ile ) = split /\t/, $l;
            $licz{$co} += $ile;
        }
    }
    return \%licz;
}

sub limit_procesu ( $n, $procesy ) {
    my $limit = $opcje{limit} or return undef;
    return int( $limit / $procesy ) + ( $n < $limit % $procesy ? 1 : 0 );
}

sub analizuj_zakres ( $plik, $typ, $wzor, $wpisy, $od, $do, $limit ) {
    my %wy;
    for my $co (qw( bledy lista wstaw wbazie ident licz )) {
        open $wy{$co}, '>:encoding(UTF-8)', sprintf( $wzor, $co )
          or die "$co: $!\n";
    }
    my %licz    = ( wszystkie => 0, sprawdzone => 0 );
    my $pozycja = $od;

    open my $we, '<:raw', $plik or die "$plik: $!\n";
    local $/ = "\x1D";
    if ( $od > 0 ) {

        # Cofnięcie o bajt: zakres może zaczynać się dokładnie na granicy rekordów
        seek $we, $od - 1, 0;
        my $reszta = <$we>;
        $pozycja = tell $we;
    }

    while ( $pozycja < $do && !( defined $limit && $licz{wszystkie} >= $limit ) )
    {
        my $surowy = <$we> // last;
        $pozycja = tell $we;
        my $dlugosc  = length $surowy;
        my $poczatek = $pozycja - $dlugosc;
        $surowy =~ s/^[\r\n]+//;
        next if $surowy eq '';
        $licz{wszystkie}++;
        $licz{urwane}++ if substr( $surowy, -1 ) ne "\x1D";

        my $r = czytaj_rekord( $surowy, $typ ) or next;
        $licz{sprawdzone}++;
        my $id = substr $r->{id}, 0, 16;

        say { $wy{lista} } tsv( $r->{id}, substr( $r->{f008}, 0, 6 ),
            $r->{tworca} );
        say { $wy{wbazie} } ( $r->{niepewny} ? 'niepewny' : 'rekord' ), "\t$id"
          if $wpisy->{rekordy}{$id};

        zapisz_bledy( \%wy, $wpisy, $r, sprawdz($r) );
        if ( $typ eq 'AUT' && !$r->{niepewny} ) {
            say { $wy{ident} } join "\t", @$_[ 0, 1 ], $r->{id}, $_->[2], $poczatek, $dlugosc
              for identyfikatory($r);
        }
    }
    say { $wy{licz} } "$_\t$licz{$_}" for sort keys %licz;
    for my $co ( sort keys %wy ) {
        close $wy{$co} or die "Zapis $co: $!\n";
    }
}

# Błędy z sprawdz() albo powtorzone(): TSV, wpisy do dodania i już będące w bazie
sub zapisz_bledy ( $wy, $wpisy, $r, @bledy ) {
    state $json   = JSON::PP->new->canonical;
    state $swieze = dni_karencji();
    my %xml;
    for my $b (@bledy) {
        my ( $klucz, $tag, $kod, $info, $szczegoly, $tylko_tsv ) = @$b;
        say { $wy->{wbazie} } "blad\t$klucz" if $wpisy->{klucze}{$klucz};

        my $stan =
            $wpisy->{klucze}{$klucz} ? 'w bazie'
          : $tylko_tsv               ? 'tylko TSV'
          : $swieze->{ $r->{enter} } ? 'karencja'
          :                            'nowy';
        if ( $stan eq 'nowy' ) {
            my $oznacz = $INFO_ZNAKI{$info} // 0;
            $xml{$oznacz} //= xml( $r, $oznacz );
            print { $wy->{wstaw} } $json->encode(
                [
                    substr( $r->{id}, 0, 16 ), substr( $r->{f009}, 0, 16 ),
                    haslo($r),                 $r->{tworca},
                    $r->{enter},               substr( $tag, 0, 3 ),
                    $kod,                      $info,
                    $xml{$oznacz}
                ]
              ),
              "\n";
        }
        say { $wy->{bledy} } tsv( $r->{enter}, $r->{tworca}, $r->{id}, $tag,
            $kod, $info, $stan, $szczegoly );
    }
}

# Identyfikatory powtórzone w kilku rekordach. Procesy nie widzą nawzajem
# swoich rekordów, więc zapisują identyfikatory z położeniem rekordu w pliku,
# a tutaj są sortowane i rekordy z grup czytane ponownie. Błędy są dopisywane
# do wyników cząstkowych, a grupy trafiają do $cel, z którego korzysta aplikacja.
sub powtorzone ( $plik, $typ, $tmp, $wpisy, $procesy, $cel ) {
    scal( "$tmp/ident", map { "$tmp/ident.$_" } 0 .. $procesy - 1 );

    my %wy;
    for my $co (qw( bledy wstaw wbazie )) {
        open $wy{$co}, '>>:encoding(UTF-8)', "$tmp/$co.0" or die "$co: $!\n";
    }
    open my $we,    '<:raw',             $plik          or die "$plik: $!\n";
    open my $grupy, '>:encoding(UTF-8)', "$cel.tmp"     or die "$cel: $!\n";
    open my $f,     '<:encoding(UTF-8)', "$tmp/ident"   or die "ident: $!\n";

    my %ile;
    my $zapisz = sub (@g) {
        my %byl;
        @g = grep { !$byl{ $_->[2] }++ } @g;
        return if @g < 2;
        my ( $rodzaj, $wartosc ) = @{ $g[0] };
        for my $g (@g) {
            seek $we, $g->[4], 0;
            read $we, my $surowy, $g->[5];
            $surowy =~ s/^[\r\n]+//;
            $g->[6] = czytaj_rekord( $surowy, $typ );
            die "Zmienił się plik $plik\n" unless $g->[6] && $g->[6]{id} eq $g->[2];
        }
        my $orcid = $rodzaj eq 'ORCID';
        my $ocena = $orcid ? ocena_grupy( map { $_->[6] } @g ) : '';
        $ile{$rodzaj}++;
        for my $g (@g) {
            my $r    = $g->[6];
            my @inne = map { "$_->[2] (" . haslo( $_->[6] ) . ')' } grep { $_ != $g } @g;
            my $reszta = @inne > 10 ? '; i jeszcze ' . ( @inne - 10 ) : '';
            splice @inne, 10 if @inne > 10;
            my $szczegoly = join '; ', $ocena ? "$wartosc, $ocena" : $wartosc,
              'także w: ' . join( '; ', @inne ) . $reszta;
            my ( $tag, $info ) = ( $g->[3], $POWTORZONE{$rodzaj} );
            zapisz_bledy( \%wy, $wpisy, $r,
                [ klucz( $r->{id}, $tag, 'a', $info ), $tag, 'a', $info, $szczegoly, $orcid ? 0 : 1 ] );
            say {$grupy} tsv( $rodzaj, $wartosc, $ocena, $r->{id}, $r->{f009},
                $r->{enter}, $r->{tworca}, haslo($r) );
        }
    };
    my @g;
    while ( my $l = <$f> ) {
        chomp $l;
        my @k = split /\t/, $l;
        if ( @g && ( $g[0][0] ne $k[0] || $g[0][1] ne $k[1] ) ) {
            $zapisz->(@g);
            @g = ();
        }
        push @g, \@k;
    }
    $zapisz->(@g);
    close $wy{$_} or die "Zapis $_: $!\n" for sort keys %wy;
    close $grupy  or die "Zapis $cel: $!\n";
    rename "$cel.tmp", $cel or die "$cel: $!\n";
    return \%ile;
}

sub tsv (@kol) {
    return join "\t", map { ( $_ // '' ) =~ s/[\t\r\n\x1D-\x1F]/ /gr } @kol;
}

# ----------------------------------------------------------------------------
# Baza danych
# ----------------------------------------------------------------------------

sub polacz () {
    my %cfg;
    open my $f, '<:encoding(UTF-8)', $CFG or die "$CFG: $!\n";
    while ( my $l = <$f> ) {
        chomp $l;
        my ( $sekcja, $klucz, $wartosc ) = split /\t/, $l;
        $cfg{$sekcja}{$klucz} = $wartosc if defined $wartosc;
    }
    my $c = $cfg{dbn} or die "Brak sekcji dbn w $CFG\n";
    return DBI->connect( "dbi:mysql:$c->{name}", $c->{user}, $c->{pass},
        { RaiseError => 1, PrintError => 0, mysql_enable_utf8 => 1 } );
}

# klucze:  wpisy otwarte lub pomijane - takiego błędu nie dodajemy ponownie
# otwarte: tylko te, które skrypt może zamknąć
# rekordy: identyfikatory otwartych wpisów
sub wczytaj_wpisy ( $dbh, $typ ) {
    my %w   = ( klucze => {}, otwarte => [], rekordy => {} );
    my $sth = $dbh->prepare( '
        SELECT  id,bnid,tag,code,info,insdate,reqdate,skipdate
        FROM    dbn
        WHERE   bnid LIKE ? AND ( donedate IS NULL OR skipdate IS NOT NULL )
    ' );
    $sth->execute( lc( substr $typ, 0, 1 ) . '%' );
    while ( my $w = $sth->fetchrow_hashref ) {
        $w->{klucz} = klucz( map { $_ // '' } @$w{qw( bnid tag code info )} );
        $w{klucze}{ $w->{klucz} } = 1;
        next if $w->{skipdate} || !$INFO_BAZY{$typ}{ $w->{info} // '' };
        push @{ $w{otwarte} }, $w;
        $w{rekordy}{ $w->{bnid} } = 1;
    }
    return \%w;
}

sub zapisz_do_bazy ( $typ, $tmp, $procesy, $zamknij ) {
    my $dbh = polacz();
    my ( $wstawione, $zamkniete ) = ( 0, 0 );
    $dbh->begin_work;
    my $ok = eval {

        # Od startu mogły dojść wpisy, np. z równoległego pk-daily.pl
        my $teraz = wczytaj_wpisy( $dbh, $typ );
        my $ins   = $dbh->prepare( '
            INSERT INTO
            dbn(id,bnid,mms,haslo,tworca,enter,tag,code,info,insdate,xml)
            VALUES(NULL,?,?,?,?,?,?,?,?,CURDATE(),?)
        ' );
        my $json = JSON::PP->new;
        for my $n ( 0 .. $procesy - 1 ) {
            open my $f, '<:encoding(UTF-8)', "$tmp/wstaw.$n"
              or die "wstaw.$n: $!\n";
            while ( my $l = <$f> ) {
                my $w = $json->decode($l);
                next if $teraz->{klucze}{ klucz( @$w[ 0, 5, 6, 7 ] ) }++;
                $ins->execute(@$w);
                $wstawione++;
            }
        }
        my $upd = $dbh->prepare( '
            UPDATE  dbn
            SET     donedate=CURDATE()
            WHERE   id=? AND donedate IS NULL AND skipdate IS NULL
        ' );
        $zamkniete += $upd->execute( $_->{id} ) for @$zamknij;
        $dbh->commit;
        1;
    };
    if ( !$ok ) {
        my $blad = $@;
        eval { $dbh->rollback };
        die "Zapis do bazy wycofany: $blad";
    }
    $dbh->disconnect;
    return ( $wstawione, $zamkniete );
}

# Otwarte wpisy, których błędu nie ma już w zrzucie
sub naprawione ( $wpisy, $tmp, $procesy ) {
    my %jest;
    for my $n ( 0 .. $procesy - 1 ) {
        open my $f, '<:encoding(UTF-8)', "$tmp/wbazie.$n"
          or die "wbazie.$n: $!\n";
        while ( my $l = <$f> ) {
            chomp $l;
            my ( $co, $klucz ) = split /\t/, $l, 2;
            $jest{$co}{$klucz} = 1;
        }
    }
    my @n;
    for my $w ( @{ $wpisy->{otwarte} } ) {
        next if $jest{blad}{ $w->{klucz} } || $jest{niepewny}{ $w->{bnid} };
        $w->{powod} =
          $jest{rekord}{ $w->{bnid} } ? 'błąd nie występuje' : 'brak rekordu';
        push @n, $w;
    }
    return @n;
}

# Powód, dla którego nie wolno zamykać wpisów, albo pusty napis. Przy małej
# liczbie otwartych wpisów udział zamykanych nic nie mówi, stąd próg 50.
sub blokada ( $do_zamkniecia, $otwarte, $rekordy, $poprzednio ) {
    return 'brak wcześniejszego przebiegu do porównania' unless $poprzednio;
    return "rekordów jest $rekordy, a poprzednio było $poprzednio"
      if $rekordy < 0.95 * $poprzednio;
    return "do zamknięcia jest $do_zamkniecia z $otwarte otwartych wpisów"
      if $otwarte >= 50 && $do_zamkniecia > 0.2 * $otwarte;
    return '';
}

# ----------------------------------------------------------------------------
# Pliki
# ----------------------------------------------------------------------------

sub polecenie (@cmd) {
    system(@cmd) == 0 or die "Błąd polecenia: @cmd\n";
}

sub pobierz ( $url, $cel ) {
    open my $f, '>:raw', $cel or die "$cel: $!\n";
    my $odp = HTTP::Tiny->new( timeout => 300 )->get(
        $url,
        {
            data_callback => sub ( $dane, $ ) {
                print {$f} $dane or die "Zapis $cel: $!\n";
            }
        }
    );
    close $f or die "Zapis $cel: $!\n";
    die "Pobieranie $url: $odp->{status} $odp->{reason} "
      . ( $odp->{status} == 599 ? $odp->{content} : '' ) . "\n"
      unless $odp->{success};
}

sub rozpakuj ( $bz2, $cel ) {
    die "Brak pliku $bz2\n" unless -s $bz2;
    polecenie( 'sh', '-c', 'lbunzip2 -c "$1" > "$2"', 'sh', $bz2, $cel );
}

# Scala wyniki cząstkowe w posortowany plik
sub scal ( $cel, @czesci ) {
    local $ENV{LC_ALL} = 'C';
    polecenie( 'sort', '-o', "$cel.tmp", @czesci );
    rename "$cel.tmp", $cel or die "$cel: $!\n";
}

# Oba pliki są posortowane bajtowo po identyfikatorze. Data z 008 i twórca to
# dwie ostatnie kolumny: starsze pliki mają przed nimi jeszcze datę z 005.
# Rekordy są porównywane tylko po identyfikatorze. Zmienione to te spośród
# wspólnych, którym zmieniła się data z 008 (zmiana twórcy się nie liczy).
sub porownaj ( $stary, $nowy, $usuniete, $wspolne, $dodane, $zmienione ) {
    my %ile = ( usuniete => 0, wspolne => 0, dodane => 0, zmienione => 0 );
    my $s = otworz_liste($stary);
    open my $n, '<:raw', $nowy     or die "$nowy: $!\n";
    open my $u, '>:raw', $usuniete or die "$usuniete: $!\n";
    open my $w, '>:raw', $wspolne  or die "$wspolne: $!\n";
    open my $d, '>:raw', $dodane   or die "$dodane: $!\n";
    open my $z, '>:raw', $zmienione or die "$zmienione: $!\n";

    my $nastepny = sub ( $f, $poprzedni ) {
        while ( my $l = <$f> ) {
            chomp $l;
            my @k = ( split /\t/, $l, -1 )[ 0, -2, -1 ];
            return \@k if !$poprzedni || $poprzedni->[0] ne $k[0];
        }
        return undef;
    };
    my $a = $nastepny->( $s, undef );
    my $b = $nastepny->( $n, undef );
    while ( $a || $b ) {
        my $por = !$a ? 1 : !$b ? -1 : $a->[0] cmp $b->[0];
        if ( $por < 0 ) {
            print {$u} join( "\t", @$a ), "\n";
            $ile{usuniete}++;
        }
        elsif ( $por > 0 ) {
            print {$d} join( "\t", @$b ), "\n";
            $ile{dodane}++;
        }
        else {
            print {$w} join( "\t", @$b ), "\n";
            $ile{wspolne}++;
            if ( $a->[1] ne $b->[1] ) {
                print {$z} join( "\t", $b->[0], $a->[1], $b->[1], $b->[2] ),
                  "\n";
                $ile{zmienione}++;
            }
        }
        $a = $nastepny->( $s, $a ) if $por <= 0;
        $b = $nastepny->( $n, $b ) if $por >= 0;
    }
    close $u or die "$usuniete: $!\n";
    close $w or die "$wspolne: $!\n";
    close $d or die "$dodane: $!\n";
    close $z or die "$zmienione: $!\n";
    return \%ile;
}

# Lista rekordów z ostatniego pełnego przebiegu przed podanym dniem.
# Przebiegi sprzed zmiany nazwy mają plik TYP-ff158.tsv.
sub poprzednia_lista ( $typ, $dzis ) {
    my %dzien;
    for my $p ( map { ( $_, "$_.gz" ) } "$KATALOG/*/$typ-ff158.tsv", "$KATALOG/*/$typ-lista.tsv" ) {
        for my $plik ( glob $p ) {
            next unless $plik =~ m{/(\d{4}-\d\d-\d\d)/[^/]+$} && $1 lt $dzis && -s $plik;
            $dzien{$1} //= $plik;    # niespakowana ma pierwszeństwo
        }
    }
    my ($ostatni) = sort { $b cmp $a } keys %dzien;
    return $ostatni ? $dzien{$ostatni} : undef;
}

# Lista do odczytu; spakowana (.gz) przez gzip -dc
sub otworz_liste ($plik) {
    my $f;
    if ( $plik =~ /\.gz\z/ ) {
        open $f, '-|', 'gzip', '-dc', $plik or die "$plik: $!\n";
    }
    else {
        open $f, '<:raw', $plik or die "$plik: $!\n";
    }
    return $f;
}

# Pakuje (gzip) listy rekordów w katalogach przebiegów sprzed co najmniej $dni dni
sub spakuj_listy ( $dzis, $dni = 7 ) {
    my ( $r, $m, $d ) = split /-/, $dzis;
    my $granica = strftime( '%Y-%m-%d', 0, 0, 12, $d - $dni, $m - 1, $r - 1900 );
    my @pliki;
    for my $kat ( glob "$KATALOG/*" ) {
        next unless -d $kat && $kat =~ m{/(\d{4}-\d\d-\d\d)(?:-proba)?\z} && $1 le $granica;
        push @pliki, grep { -f } glob "$kat/*-lista*.tsv $kat/*-ff158.tsv";
    }
    return 0 unless @pliki;
    my $gz = -x '/usr/bin/pigz' ? 'pigz' : 'gzip';
    for my $p (@pliki) {
        system( $gz, '-f', $p ) == 0 or warn "$gz $p: kod $?\n";
    }
    return scalar @pliki;
}

sub liczba_wierszy ($plik) {
    my $f = otworz_liste($plik);
    my $n = 0;
    $n++ while <$f>;
    return $n;
}

# ----------------------------------------------------------------------------
# Przebieg
# ----------------------------------------------------------------------------

my ( $start, $do_usuniecia );

sub komunikat ($tekst) {
    printf "%6d s  %s\n", time - $start, $tekst;
}

sub przetworz_typ ( $typ, $kat, $dzis ) {
    my $pelny   = !$opcje{limit} && !$opcje{plik};
    my $procesy = $opcje{procesy};
    my $tmp     = "$kat/.tmp-$typ";
    remove_tree($tmp);
    make_path($tmp);

    komunikat("== $typ ==");
    my $dbh   = polacz();
    my $wpisy = wczytaj_wpisy( $dbh, $typ );
    $dbh->disconnect;

    my $plik = $opcje{plik};
    if ( !$plik ) {
        my $z = $ZRODLO{$typ};
        $plik = $do_usuniecia = "$tmp/$z->{plik}";
        if ( $opcje{local} ) {
            komunikat("Rozpakowuję $ARCHIWUM/$z->{plik}.bz2");
            rozpakuj( "$ARCHIWUM/$z->{plik}.bz2", $plik );
        }
        else {
            komunikat("Pobieram $z->{url}");
            pobierz( $z->{url}, $plik );
        }
    }

    komunikat("Analiza, liczba procesów: $procesy");
    my $licz = analizuj( $plik, $typ, $tmp, $wpisy, $procesy );
    if ( $typ eq 'AUT' && !$licz->{urwane} ) {
        my $ile = powtorzone( $plik, $typ, $tmp, $wpisy, $procesy, "$kat/$typ-powtorzone.tsv" );
        komunikat( 'Powtórzone identyfikatory: '
              . ( join( ', ', map { "$_ $ile->{$_}" } sort keys %$ile ) || 'brak' ) );
    }
    unlink $do_usuniecia if $do_usuniecia;
    undef $do_usuniecia;
    komunikat("Rekordy: $licz->{wszystkie}, sprawdzone: $licz->{sprawdzone}");
    die "Plik kończy się urwanym rekordem\n" if $licz->{urwane};

    my @n = 0 .. $procesy - 1;
    scal( "$kat/$typ-bledy.tsv", map { "$tmp/bledy.$_" } @n );

    my ( @zamknij, $blokada );
    if ($pelny) {
        my $lista = "$kat/$typ-lista.tsv";
        scal( $lista, map { "$tmp/lista.$_" } @n );

        my $poprzedni = poprzednia_lista( $typ, $dzis );
        my $ile_bylo  = 0;
        if ($poprzedni) {
            $ile_bylo = liczba_wierszy($poprzedni);
            my $ile = porownaj( $poprzedni, $lista,
                map { "$kat/$typ-lista-$_.tsv" } qw( deleted common added changed ) );
            komunikat( "Względem $poprzedni: dodane $ile->{dodane}, "
                  . "usunięte $ile->{usuniete}, wspólne $ile->{wspolne}, "
                  . "w tym ze zmienioną datą z 008 $ile->{zmienione}" );
        }

        my @naprawione = naprawione( $wpisy, $tmp, $procesy );
        my $otwarte    = @{ $wpisy->{otwarte} };
        $blokada =
          blokada( scalar @naprawione, $otwarte, $licz->{sprawdzone},
            $ile_bylo );
        my $zamykam =
          $opcje{baza} && ( !$blokada || $opcje{'wymus-zamkniecie'} );
        @zamknij = @naprawione if $zamykam;

        open my $f, '>', "$kat/$typ-naprawione.tsv" or die "naprawione: $!\n";
        say {$f} tsv( @$_{qw( id bnid tag code info insdate reqdate powod )} )
          for @naprawione;
        close $f or die "naprawione: $!\n";

        komunikat( 'Naprawione wpisy w bazie: '
              . scalar(@naprawione)
              . " z $otwarte otwartych" );
        if ( $blokada && @naprawione ) {
            komunikat( $zamykam
                ? "UWAGA: zamykam mimo blokady ($blokada)"
                : "UWAGA: zamykanie zablokowane ($blokada)" );
        }
    }

    if ( $opcje{baza} ) {
        my ( $w, $z ) = zapisz_do_bazy( $typ, $tmp, $procesy, \@zamknij );
        komunikat("Baza: dodane $w, zamknięte $z");
    }
    else {
        komunikat('Baza bez zmian (brak opcji --baza)');
    }
    podsumuj("$kat/$typ-bledy.tsv");
    remove_tree($tmp);
}

sub podsumuj ($plik) {
    my ( %ile, %stany );
    open my $f, '<', $plik or die "$plik: $!\n";
    while ( my $l = <$f> ) {
        my ( $info, $stan ) = ( split /\t/, $l )[ 5, 6 ];
        $ile{$info}{$stan}++;
    }
    my @stany = ( 'nowy', 'w bazie', 'karencja', 'tylko TSV' );
    printf "\n%-34s" . ' %10s' x @stany . "\n", 'Błąd', @stany;
    for my $info ( sort keys %ile ) {
        printf "%-34s" . ' %10d' x @stany . "\n", $info,
          map { $ile{$info}{$_} // 0 } @stany;
    }
    print "\n";
}

sub liczba_rdzeni () {
    my $n = `nproc 2>/dev/null` // '';
    return $n =~ /^(\d+)/ && $1 > 0 ? $1 : 4;
}

my $UZYCIE = <<'EOF';
Użycie: pk-daily-check.pl [opcje]

  --baza               zapisuje błędy do bazy i zamyka naprawione wpisy;
                       bez tej opcji baza nie jest zmieniana
  --typ AUT|BIB        tylko jeden typ rekordów
  --local              ostatni zrzut z /home/rd/polaczone-katalogi zamiast pobierania
  --plik ŚCIEŻKA       gotowy plik ISO 2709 (wymaga --typ)
  --limit N            najwyżej N rekordów każdego typu
  --procesy N          liczba procesów (domyślnie: liczba rdzeni)
  --roznica N          rok wydania późniejszy o co najmniej N lat (2)
  --od-roku RRRR       do bazy tylko lata wydania od RRRR (2026)
  --karencja N         nie dodaje błędów z rekordów z ostatnich N dni (15)
  --wymus-zamkniecie   zamyka naprawione wpisy mimo blokady
  --a0b0               błędy rekordów a0/b0 (spoza BN) także do bazy
EOF

sub main () {
    $| = 1;
    $start = time;
    GetOptions( \%opcje, 'baza', 'typ=s', 'local', 'plik=s', 'limit=i',
        'procesy=i', 'roznica=i', 'od-roku=i', 'karencja=i',
        'wymus-zamkniecie', 'a0b0', 'help' )
      && !@ARGV
      or die $UZYCIE;
    if ( $opcje{help} ) { print $UZYCIE; return }

    my $typ = $opcje{typ};
    die "Nieznany typ: $typ\n" if defined $typ && !$ZRODLO{$typ};
    die "--plik wymaga --typ\n"                if $opcje{plik} && !$typ;
    die "--plik i --local wykluczają się\n"    if $opcje{plik} && $opcje{local};
    die "Brak pliku $opcje{plik}\n"            if $opcje{plik} && !-s $opcje{plik};
    die "Wartości liczbowe nie mogą być ujemne\n"
      if grep { $opcje{$_} < 0 } qw( limit procesy roznica karencja );
    $opcje{procesy} ||= liczba_rdzeni();

    make_path($KATALOG);
    open my $blokada, '>', "$KATALOG/.lock" or die "$KATALOG/.lock: $!\n";
    flock $blokada, LOCK_EX | LOCK_NB or die "Skrypt jest już uruchomiony\n";

    # Niepełne przebiegi mają osobny katalog, żeby nie służyły do porównań
    my $dzis = strftime( '%Y-%m-%d', localtime );
    my $kat  = "$KATALOG/$dzis";
    $kat .= '-proba' if $opcje{limit} || $opcje{plik};
    make_path($kat);

    my $glowny = $$;
    local $SIG{INT}  = sub { die "Przerwano\n" };
    local $SIG{TERM} = sub { die "Przerwano\n" };
    my $ok = eval {
        przetworz_typ( $_, $kat, $dzis ) for $typ ? $typ : sort keys %ZRODLO;
        1;
    };
    my $blad = $@;
    unlink $do_usuniecia if $do_usuniecia && $$ == $glowny;
    die $blad unless $ok;
    if ( !$opcje{limit} && !$opcje{plik} ) {
        my $n = spakuj_listy($dzis);
        komunikat("Spakowane listy sprzed tygodnia: $n") if $n;
    }
    komunikat("Gotowe: $kat");
}

main() unless caller;

1;
