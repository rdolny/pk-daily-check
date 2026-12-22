#!/usr/bin/perl

# Uruchomienie: prove t/    Testy nie łączą się z bazą ani z siecią.

use v5.36;
use utf8;
use open qw( :std :encoding(UTF-8) );
use Test::More;
use File::Temp qw( tempdir );
use File::Path qw( make_path );
use FindBin;

require "$FindBin::Bin/../pk-daily-check.pl";
our %opcje;

my $F008 = '200101s2020    pl a          000 0 pol c';

# Składa surowy rekord. Pola: [ tag, treść ]; "$" w treści oznacza separator
# podpola, a "\$" zwykły znak dolara.
sub surowy (@pola) {
    my ( $kat, $dane ) = ( '', '' );
    for my $p (@pola) {
        my ( $tag, $v ) = @$p;
        if ( $tag !~ /^00\d$/ ) {
            $v =~ s/(?<!\\)\$/\x1F/g;
            $v =~ s/\\\$/\$/g;
        }
        utf8::encode($v);
        $v .= "\x1E";
        $kat .= sprintf '%s%04d%05d', $tag, length $v, length $dane;
        $dane .= $v;
    }
    my $baza = 24 + length($kat) + 1;
    my $dl   = $baza + length($dane) + 1;
    return sprintf( '%05dnam a22%05d i 4500', $dl, $baza )
      . "$kat\x1E$dane\x1D";
}

sub bib (@pola) {
    my %jest = map { $_->[0] => 1 } @pola;
    unshift @pola, grep { !$jest{ $_->[0] } }[ '001', 'b1000000000001' ],
      [ '005', '20200101000000.0' ], [ '008', $F008 ],
      [ '009', '991234' ], [ '040', '  $aWA N$cKR U/BJ' ],
      [ '245', '10$aTytuł$bdodatek' ];
    return surowy(@pola);
}

sub aut (@pola) {
    return surowy(
        [ '001', 'a1000000000001' ], [ '008', $F008 ],
        [ '040', '  $aWA N' ],       @pola
    );
}

# Znalezione błędy jako "pole podpole info"
sub bledy ( $surowy, $typ = 'BIB' ) {
    my $r = main::czytaj_rekord( $surowy, $typ );
    return [ sort map { "$_->[1] $_->[2] $_->[3]" } main::sprawdz($r) ];
}

sub aut100 ( $pole, @oczekiwane ) {
    is_deeply( bledy( aut( [ '100', "1 $pole" ] ), 'AUT' ),
        \@oczekiwane, "AUT 100 $pole" );
}

is length($F008), 40, 'wzorcowe pole 008 ma 40 znaków';
is_deeply bledy( bib() ), [], 'poprawny BIB';
aut100('$aKowalski, Jan$d(1920-2005)');

# Zakres i dane rekordu
is main::czytaj_rekord( bib( [ '001', 'x0000000000001' ] ), 'BIB' ), undef,
  'rekord spoza a/b jest poza zakresem';

# Zakres kontroli: a1/b1 zawsze wszystkimi; a0/b0 wszystkimi przy 008 o
# długości 40, inaczej tylko 100 i 700; błędy a0/b0 tylko do TSV bez --a0b0
sub flagi ( $surowy, $typ = 'BIB' ) {
    return [ sort map { "$_->[1] $_->[3] $_->[5]" } main::sprawdz( main::czytaj_rekord( $surowy, $typ ) ) ];
}
is_deeply flagi( bib( [ '008', '200101s2020' ], [ '650', '99$aX' ], [ '700', '1 $bII' ] ) ),
  [ '008 długość 008 0', '650 błędny wskaźnik 1', '700 brak wymaganego podpola 0' ],
  'b1 ze złą 008: wszystkie kontrole, długość 008 do bazy';
is_deeply flagi( bib( [ '001', 'b0000000000001' ], [ '650', '99$aX' ], [ '700', '1 $bII' ] ) ),
  [ '700 brak wymaganego podpola 1' ],
  'b0 z poprawną 008: wszystkie kontrole oprócz wskaźników, tylko TSV';
is_deeply flagi( bib( [ '001', 'b0000000000001' ], [ '008', '200101s2020' ], [ '650', '99$aX' ], [ '500', '  $a$x' ],
        [ '700', '1 $bII' ] ) ),
  [ '008 długość 008 1', '700 brak wymaganego podpola 1' ],
  'b0 ze złą 008: tylko 100 i 700 (i długość 008), tylko TSV';
is_deeply flagi( surowy( [ '001', 'a0000000000001' ], [ '008', 'x' ], [ '100', '1 $aKowalski (1920)' ], [ '400', '9 $aX' ] ), 'AUT' ),
  [ '008 długość 008 1', '100 cyfry w 100$a 1' ],
  'a0 ze złą 008: tylko 100';
{
    local $main::opcje{a0b0} = 1;
    is_deeply flagi( bib( [ '001', 'b0000000000001' ], [ '700', '1 $bII' ] ) ),
      ['700 brak wymaganego podpola 0'], 'z --a0b0 błędy b0 do bazy';
}
is_deeply flagi( bib( [ '001', 'b2000000000001' ] ) ), ['001 nietypowy identyfikator 1'], 'b2: nietypowy identyfikator';
is_deeply flagi( bib( [ '008', "$F008 " ] ) ), [], '008: 41 znaków ze spacją na końcu (eksport) poprawne';
is_deeply flagi( bib( [ '008', "${F008}x" ] ) ), ['008 długość 008 0'], '008: 41 znaków z innym znakiem na końcu';
is_deeply flagi( bib( [ '008', "$F008  " ] ) ), ['008 długość 008 0'], '008: 42 znaki ze spacjami na końcu';
is_deeply flagi( bib( [ '001', 'b0000000000001' ], [ '008', "$F008 " ], [ '650', '99$aX' ], [ '500', '  $a$x' ] ) ),
  ['500 pole bez alfanumerycznych 1'], 'b0 z 008 41 ze spacją: pełne kontrole';

{
    my $r = main::czytaj_rekord( bib(), 'BIB' );
    is $r->{tworca},     'KR U',          'twórca z 040$c bez części po ukośniku';
    is $r->{enter},      '200101',        'data utworzenia';
    is $r->{f009},       '991234',        'mms';
    is main::haslo($r), 'Tytuł dodatek', 'hasło z 245';
}

# Tagi
is_deeply bledy( bib( [ '9*6', '  $ax' ], [ '700', '1 $bII' ] ) ),
  [ '700 a brak wymaganego podpola', '9*6 _ tag spoza MARC' ],
  'błędny tag nie przerywa pozostałych kontroli';
is_deeply bledy( bib( [ '670', '  $ax' ] ) ), ['670 _ tag spoza MARC'],
  'trzycyfrowy tag spoza MARC';
is_deeply bledy( bib( [ '920', '  $ax' ] ) ), [], 'pole lokalne';
is_deeply bledy( aut( [ '675', '  $ax' ], [ '675', '  $ax' ] ), 'AUT' ), [],
  '675 w AUT pomijane';
is_deeply bledy( bib( [ '240', '10$ax' ], [ '240', '10$ay' ] ) ),
  ['240 _ wielokrotne niepowtarzalne'], 'powtórzone niepowtarzalne';
is_deeply bledy( bib( [ '500', '  $ax' ], [ '500', '  $ay' ] ) ), [],
  'powtórzone powtarzalne';

# Pola puste
is_deeply bledy( bib( [ '500', '  $a. - ' ] ) ),
  ['500 _ pole bez alfanumerycznych'], 'pole bez liter i cyfr';
is_deeply bledy( bib( [ '500', '  $a-$bЖ' ] ) ), [], 'litera spoza ASCII';

# Dolar
is_deeply bledy( bib( [ '500', '  $atekst \$e Autor' ] ) ),
  ['500 a dolar w podpolu'], 'dolar wewnątrz podpola';
is_deeply bledy( bib( [ '500', '  $acena 5 \$ lub \$5' ] ) ), [],
  'zwykły znak dolara';

# AUT 100
aut100( '$aKowalski, Jan (1920-2005)', '100 a cyfry w 100$a' );
aut100( '$aKowalski, Jan$c1920-2005',  '100 c cyfry w 100$c' );
aut100( '$aKowalski, Jan$dmalarz',     '100 d brak cyfr w 100$d' );
aut100( '$aKowalski, Jan$d(2005-1920)', '100 d urodzony po śmierci' );
aut100('$aCezar$d(0100-0044 p.n.e.)');

# BIB 100 i 700
is_deeply bledy( bib( [ '700', '1 $aKowalski$d1990-1920' ] ) ),
  ['700 d urodzony po śmierci'], 'odwrócone daty w 700';
is_deeply bledy( bib( [ '100', '1 $aA$aB$d1900-$d1901-' ] ) ),
  [ '100 a wielokrotne podpole', '100 d wielokrotne podpole' ],
  'powtórzone podpola';
is_deeply bledy( bib( [ '008', '200101s2020' ], [ '700', '1 $bII' ] ) ),
  [ '008 _ długość 008', '700 a brak wymaganego podpola' ],
  'złe 008 nie wyłącza pozostałych kontroli';

# Rok
sub rok ( $utworzony, $f008, $c260 ) {
    my $r = main::czytaj_rekord(
        bib(
            [ '008', "${utworzony}0101s$f008    pl a          000 0 pol c" ],
            [ '260', "  \$c$c260" ]
        ),
        'BIB'
    );
    return [ map { [ @$_[ 1, 2, 4 ], $_->[5] ? 'tsv' : 'baza' ] }
          main::sprawdz($r) ];
}
is_deeply rok( 25, 2026, '2026' ), [], 'różnica jednego roku';
is_deeply rok( 24, 2026, '2026' ), [ [ '008', '_', '2024 vs 2026', 'baza' ] ],
  'różnica dwóch lat w 008';
is_deeply rok( 24, 2024, '[2026]' ), [ [ '260', 'c', '2024 vs 2026', 'baza' ] ],
  'różnica tylko w 260$c';
is_deeply rok( 18, 2018, 'cop. 2021' ),
  [ [ '260', 'c', '2018 vs 2021', 'tsv' ] ], 'rok poniżej progu tylko do TSV';
is_deeply rok( 98, 1998, '1998' ), [], 'rekord z XX wieku';
is_deeply rok( 98, 2002, '2002' ), [ [ '008', '_', '1998 vs 2002', 'tsv' ] ],
  'rok 98 to 1998';

# Uszkodzenia
{
    my $s = bib( [ '500', '  $ax' ] );
    ( my $zly = $s ) =~ s/(500\d{4})\d{5}(?=\x1E)/${1}99999/;
    my $r = main::czytaj_rekord( $zly, 'BIB' );
    is $r->{problemy}[0], 'błędne pozycje pól w katalogu', 'złe pozycje';
    is $r->{pola}{500}[0][1], "  \x1Fax", 'pola odczytane mimo złych pozycji';

    my ( $b, @reszta ) = grep { !$_->[5] } main::sprawdz($r);
    is $b, undef, 'uszkodzony rekord nie daje wpisów do bazy';

    # Pole dłuższe niż 9999 bajtów ma w katalogu długość 0000
    ( $zly = bib( [ '500', '  $a' . 'x' x 12 ], [ '665', '  $ax' ] ) ) =~
      s/500\K\d{4}(?=\d{5}665)/0000/;
    $r = main::czytaj_rekord( $zly, 'BIB' );
    ok $r->{niepewny}, 'długość 0000';
    is_deeply [ map { "$_->[1] $_->[5]" } main::sprawdz($r) ], [ ' 1', '665 1' ],
      'przekłamany tag tylko do TSV';

    $r = main::czytaj_rekord( bib( [ '001', "b1000000000001\n" ] ), 'BIB' );
    is $r->{id}, 'b1000000000001', 'identyfikator bez znaku nowej linii';
    is +( main::sprawdz($r) )[0][3], 'nietypowy identyfikator',
      'znak nowej linii w 001 zgłoszony';

    ( $zly = $s ) =~ s/Tytu../Tytu\xFFx/s;
    $r = main::czytaj_rekord( $zly, 'BIB' );
    is $r->{problemy}[0], 'błędne UTF-8 w polu 245: FF', 'błędne UTF-8';

    ( $zly = $s ) =~ s/^.{12}\K\d{5}/xxxxx/s;
    $r = main::czytaj_rekord( $zly, 'BIB' );
    is $r->{id}, 'b1000000000001', 'identyfikator mimo złej etykiety';
    ok defined main::xml($r), 'XML uszkodzonego rekordu';
}

# Niewłaściwe znaki: pole, podpole, info, tylko TSV
sub znaki (@pola) {
    my $r = main::czytaj_rekord( bib(@pola), 'BIB' );
    return [ map { "$_->[0] $_->[1] $_->[2]" . ( $_->[4] ? ' tsv' : '' ) }
          main::k_znaki($r) ];
}
for my $t (
    [ "Zwykły „tekst” – ąęł, d’Or, Ёлка И́", [], 'poprawny tekst' ],
    [ "a\tb",         ['500 a znak kontrolny'],          'tabulator' ],
    [ "a\n",          ['500 a znak kontrolny'],          'nowa linia na końcu' ],
    [ "e-book.\x{200B}", ['500 a znak niewidoczny'],     'spacja zerowa' ],
    [ "Eko\x{AD}nom", ['500 a znak niewidoczny'],        'miękki łącznik' ],
    [ "Ya\x{92}n",    ['500 a błędne kodowanie znaków'], 'znak sterujący C1' ],
    [ "okr\x{FFFD}g", ['500 a błędne kodowanie znaków'], 'znak zastępczy' ],
    [ "Szko\x{C5}\x{201A}a", ['500 a błędne kodowanie znaków'], 'ł jako Å‚' ],
    [ "Å si – 100 Å dicker, Kjell Å Modéer", [], 'zwykłe Å' ],
    [ 'amazon.pl/ref=1?__mk_pl_PL=ÅMÅŽÕÑ', [], 'adres z Amazona' ],
    [ "Hartung \x{200D}-W", ['500 a znak niewidoczny'], 'ZWJ po spacji' ],
    [ "a\x{A0}b",     ['500 a nietypowa spacja'],    'twarda spacja' ],
    [ "\x{98}The\x{9C} history", [],  'znaczniki niesortowania' ],
    [ "history \x{9C} x", ['500 a błędne kodowanie znaków'], 'samo U+009C' ],
    [ "Manns\x{200F}", ['500 a znak niewidoczny'], 'RLM w tekście łacińskim' ],
    [ "\x{200F}שלום", [],                       'RLM w tekście hebrajskim' ],
    [ "یوسف\x{200C}پور", [],                    'ZWNJ w tekście perskim' ],
    [ "Hartung\x{200D}-W", ['500 a znak niewidoczny'], 'ZWJ po łacińskiej' ],
    [ "鶴見\x{3000}太郎", [],                      'spacja ideograficzna' ],
    [ "x\x{200B}\t\x{200B}",
        [ '500 a znak kontrolny', '500 a znak niewidoczny' ], 'dwa rodzaje' ],
  )
{
    is_deeply znaki( [ '500', "  \$a$t->[0]" ] ), $t->[1], "znaki: $t->[2]";
}
is_deeply znaki( [ '950', "  \$zBiblioteka\n" ] ),
  ['950 z znak kontrolny tsv'], 'znaki: pole lokalne tylko do TSV';
is_deeply znaki( [ '500', "\x{200B} \$ax" ], [ '007', "ta\n" ] ),
  [ '500 _ znak niewidoczny', '007 _ znak kontrolny' ],
  'znaki: wskaźniki i pole kontrolne';

{
    my $r = main::czytaj_rekord(
        bib(
            [ '040', "  \$aWA\x{200B} N\n" ],
            [ '245', "10\$aTy\x{200B}tuł\tx" ]
        ),
        'BIB'
    );
    is $r->{tworca},    'WA N',    'twórca bez niewidocznych znaków';
    is main::haslo($r), 'Tytuł x', 'hasło bez niewidocznych znaków';
    my ($b) = grep { $_->[0] eq '245' && $_->[2] eq 'znak niewidoczny' }
      main::k_znaki($r);
    is $b->[3], 'U+200B: Ty[U+200B]tuł[U+0009]x', 'szczegóły z kodem znaku';
    my $z = sub (@o) {
        MARC::Record->new_from_xml( main::xml( $r, @o ) )->subfield( '245', 'a' );
    };
    is $z->(1), 'Ty[U+200B]tuł[U+0009]x', 'XML z oznaczonymi znakami';
    is $z->(),  "Ty\x{200B}tuł\tx",       'XML bez oznaczeń';

    # Surogat zapisany w UTF-8 (ED A0 80) jest błędny, choć Perl go czyta
    ( my $zly = bib() ) =~ s/Tytu../Tyt\xED\xA0\x80/s;
    my $s = main::czytaj_rekord( $zly, 'BIB' );
    is $s->{problemy}[0], 'błędne UTF-8 w polu 245: ED A0 80', 'surogat';
    ok scalar( grep { $_->[2] eq 'błędne kodowanie znaków' }
          main::k_znaki($s) ), 'błędne bajty zgłoszone przy podpolu';
}

# XML czytelny dla aplikacji
{
    my $r = main::czytaj_rekord(
        bib( [ '9*6', '  $aŻółć & <b>' ], [ '500', '  ' ] ), 'BIB' );
    my $rec = MARC::Record->new_from_xml( main::xml($r) );
    is $rec->subfield( '999', 'a' ), 'Żółć & <b>', 'błędny tag jako 999';
    is $rec->subfield( '245', 'a' ), 'Tytuł',      'polskie litery w XML';
    is $rec->field('008')->data, $F008, '008 w XML bez zmian';
}

# Podział pliku na zakresy: każdy rekord dokładnie raz
{
    my $kat = tempdir( CLEANUP => 1 );
    open my $f, '>:raw', "$kat/dane.marc" or die $!;
    for my $n ( 1 .. 50 ) {
        print {$f} bib(
            [ '001', sprintf 'b1%012d', $n ],
            [ '500', '  $a' . ( 'x' x ( $n * 7 % 97 ) ) . ' \$e y' ]
        );
    }
    close $f;

    # Pierwszy błąd jest już w bazie, drugi wpis dotyczy naprawionego pola,
    # trzeci rekordu, którego nie ma
    my @otwarte = map { { bnid => $_->[0], klucz => main::klucz(@$_) } } (
        [ 'b1000000000001', '500', 'a', 'dolar w podpolu' ],
        [ 'b1000000000002', '245', '_', 'pole bez alfanumerycznych' ],
        [ 'b1999999999999', '500', 'a', 'dolar w podpolu' ],
    );
    my $wpisy = {
        otwarte => \@otwarte,
        klucze  => { map { $_->{klucz} => 1 } @otwarte },
        rekordy => { map { $_->{bnid}  => 1 } @otwarte },
    };

    my @wyniki;
    for my $procesy ( 1, 3, 8, 64 ) {
        my $tmp = "$kat/$procesy";
        mkdir $tmp;
        my $licz =
          main::analizuj( "$kat/dane.marc", 'BIB', $tmp, $wpisy, $procesy );
        is $licz->{sprawdzone}, 50, "50 rekordów, procesy: $procesy";
        main::scal( "$tmp/b", map { "$tmp/bledy.$_" } 0 .. $procesy - 1 );
        push @wyniki, do { local ( @ARGV, $/ ) = "$tmp/b"; <> };
        main::scal( "$tmp/f", map { "$tmp/lista.$_" } 0 .. $procesy - 1 );
        is do { local ( @ARGV, $/ ) = "$tmp/f"; <> },
          join( '',
            map { sprintf "b1%012d\t%s\tKR U\n", $_, substr( $F008, 0, 6 ) }
              1 .. 50 ),
          "lista: id, data z 008, twórca, procesy: $procesy";
        is_deeply
          [ map { "$_->{bnid} $_->{powod}" }
              main::naprawione( $wpisy, $tmp, $procesy ) ],
          [
            'b1000000000002 błąd nie występuje',
            'b1999999999999 brak rekordu'
          ],
          "naprawione, procesy: $procesy";
    }
    is $_, $wyniki[0], 'te same błędy' for @wyniki[ 1 .. $#wyniki ];
    is scalar( () = $wyniki[0] =~ /\tnowy\t/g ),    49, '49 nowych błędów';
    is scalar( () = $wyniki[0] =~ /\tw bazie\t/g ), 1,  'jeden już w bazie';

    local $opcje{limit} = 10;
    mkdir "$kat/limit";
    is main::analizuj( "$kat/dane.marc", 'BIB', "$kat/limit", $wpisy, 3 )
      ->{wszystkie}, 10, 'limit';
}

# Porównanie dni, także z plikiem, który ma jeszcze datę z 005
for my $z005 ( 1, 0 ) {
    my $kat = tempdir( CLEANUP => 1 );
    my %tresc = (
        stary => "b11\tx\t200101\tA\nb12\tx\t200102\tA\nb14\tx\t200104\tA\n",
        nowy  => "b12\t200102\tB\nb13\t200103\tA\nb14\t200114\tA\n",
    );
    $tresc{stary} =~ s/\tx\t/\t/g unless $z005;
    for my $p ( keys %tresc ) {
        open my $f, '>', "$kat/$p" or die $!;
        print {$f} $tresc{$p};
    }
    is_deeply main::porownaj( map { "$kat/$_" } qw( stary nowy u w d z ) ),
      { usuniete => 1, wspolne => 2, dodane => 1, zmienione => 1 },
      'liczba zmian';
    my ( $u, $w, $d, $z ) =
      map { local ( @ARGV, $/ ) = "$kat/$_"; <> } qw( u w d z );
    is $u, "b11\t200101\tA\n", 'usunięte';
    is $w, "b12\t200102\tB\nb14\t200114\tA\n", 'wspólne';
    is $z, "b14\t200104\t200114\tA\n", 'zmieniona data z 008, nie twórca';
    is $d, "b13\t200103\tA\n", 'dodane';
}

# Porównanie ze spakowaną listą
{
    my $kat = tempdir( CLEANUP => 1 );
    open my $f, '>', "$kat/stary" or die $!;
    print {$f} "b11\t200101\tA\nb12\t200102\tA\n";
    close $f;
    system( 'gzip', "$kat/stary" ) == 0 or die 'gzip';
    open $f, '>', "$kat/nowy" or die $!;
    print {$f} "b12\t200102\tA\n";
    close $f;
    is_deeply main::porownaj( "$kat/stary.gz", map { "$kat/$_" } qw( nowy u w d z ) ),
      { usuniete => 1, wspolne => 1, dodane => 0, zmienione => 0 }, 'porównanie ze spakowaną listą';
    is main::liczba_wierszy("$kat/stary.gz"), 2, 'liczba wierszy spakowanej listy';
}

# Poprzednia lista: także pod starą nazwą TYP-ff158.tsv, bez przebiegów próbnych
{
    my $kat = tempdir( CLEANUP => 1 );
    no warnings 'once';
    local $main::KATALOG = $kat;
    my %pliki = (
        '2026-12-12/BIB-ff158.tsv'      => 1,
        '2026-12-13/BIB-ff158.tsv'      => 1,
        '2026-12-14-proba/BIB-lista.tsv' => 1,
        '2026-12-14/AUT-lista.tsv'      => 1,
        '2026-12-15/BIB-lista.tsv'      => 1,
    );
    for my $p ( keys %pliki ) {
        make_path( "$kat/" . ( $p =~ s{/[^/]+$}{}r ) );
        open my $f, '>', "$kat/$p" or die $!;
        print {$f} "x\n";
    }
    is main::poprzednia_lista( 'BIB', '2026-12-15' ),
      "$kat/2026-12-13/BIB-ff158.tsv", 'poprzednia lista pod starą nazwą';
    is main::poprzednia_lista( 'AUT', '2026-12-15' ),
      "$kat/2026-12-14/AUT-lista.tsv", 'poprzednia lista';
    is main::poprzednia_lista( 'BIB', '2026-12-16' ),
      "$kat/2026-12-15/BIB-lista.tsv", 'poprzednia lista: najnowsza';

    # Pakowanie list starszych niż tydzień (także przebiegów próbnych)
    for my $p ( '2026-12-15/BIB-bledy.tsv', '2026-12-15/BIB-lista-common.tsv' ) {
        open my $f, '>', "$kat/$p" or die $!;
        print {$f} "x\n";
    }
    is main::spakuj_listy( '2026-12-21', 7 ), 4, 'spakowane listy sprzed 14 grudnia';
    ok -f "$kat/2026-12-13/BIB-ff158.tsv.gz" && !-f "$kat/2026-12-13/BIB-ff158.tsv", 'stara lista spakowana';
    ok -f "$kat/2026-12-14-proba/BIB-lista.tsv.gz", 'lista próbna spakowana';
    ok -f "$kat/2026-12-15/BIB-lista.tsv", 'lista z ostatniego tygodnia bez zmian';
    is main::poprzednia_lista( 'AUT', '2026-12-15' ),
      "$kat/2026-12-14/AUT-lista.tsv.gz", 'poprzednia lista spakowana';
    is main::spakuj_listy( '2026-12-23', 7 ), 2, 'później: listy z 15 grudnia';
    ok -f "$kat/2026-12-15/BIB-bledy.tsv", 'pliki błędów nie są pakowane';
    is main::spakuj_listy( '2026-12-23', 7 ), 0, 'drugi raz nic';
}

# Wskaźniki (tabela z zestawień LoC)
is_deeply bledy( bib( [ '650', ' 7$aHistoria$2DBN' ], [ '700', '1 $aKowalski, Jan' ] ) ), [],
  'poprawne wskaźniki BIB';
is_deeply bledy( bib( [ '245', '1x$aTytuł' ] ) ), ['245 _ błędny wskaźnik'], 'BIB 245 ind2 spoza 0-9';
is_deeply bledy( bib( [ '650', '99$aHistoria' ] ) ), ['650 _ błędny wskaźnik'], 'BIB 650 oba wskaźniki';
is_deeply bledy( bib( [ '500', '1 $aUwaga' ] ) ), ['500 _ błędny wskaźnik'], 'BIB 500: wskaźnik nieokreślony musi być spacją';
is_deeply bledy( aut( [ '100', '2 $aKowalski, Jan' ] ), 'AUT' ), ['100 _ błędny wskaźnik'], 'AUT 100 ind1 2';
is_deeply bledy( aut( [ '100', '1 $aKowalski, Jan' ], [ '400', '0 $aJan' ] ), 'AUT' ), [], 'poprawne wskaźniki AUT';
is_deeply bledy( bib( [ '880', 'xx$6245-01$aTytuł' ], [ '949', 'zz$aLokalne' ] ) ), [], 'bez sprawdzania 880 i pól z 9';
is_deeply bledy( bib( [ '500', '$aBez wskaźników' ] ) ), ['500 _ błędny wskaźnik'], 'brak wskaźników';
{
    my $r = main::czytaj_rekord( bib( [ '650', '39$aHistoria' ] ), 'BIB' );
    my ($b) = grep { $_->[3] eq 'błędny wskaźnik' } main::sprawdz($r);
    is $b->[4], "ind1 '3' (dozwolone: #012); ind2 '9' (dozwolone: 01234567)", 'szczegóły błędu';
    is $b->[5], 1, 'na razie tylko do TSV';
}

# Identyfikatory zewnętrzne w 024
sub a024 (@pola) { return bledy( aut( [ '100', '1 $aKowalski, Jan' ], map { [ '024', "7 $_" ] } @pola ), 'AUT' ) }
my $ORCID = 'https://orcid.org/0000-0002-1825-0097';
is_deeply a024( "\$a$ORCID\$2orcid", '$ahttp://viaf.org/viaf/123$2viaf', '$ahttps://isni.org/isni/0000000121032683$2isni' ), [],
  'poprawne 024';
is_deeply a024('$a0000-0002-1694-233X$2orcid'), ['024 a nietypowy zapis ORCID'], 'ORCID z X, bez adresu';
is_deeply a024("\$a$ORCID\$2doi"), ['024 2 błędne źródło w 024$2'], 'ORCID z błędnym $2';
is_deeply a024('$ahttp://viaf.org/viaf/123$2orcid'), ['024 2 błędne źródło w 024$2'], 'VIAF oznaczony jako ORCID';
is_deeply a024( "\$a$ORCID\$2orcid", '$a0000-0002-1694-233X$2orcid' ),
  [ '024 a kilka ORCID w rekordzie', '024 a nietypowy zapis ORCID' ], 'dwa różne ORCID';
is_deeply a024( "\$a$ORCID\$2orcid", "\$a$ORCID\$2orcid" ), [], 'ten sam ORCID dwa razy';
for my $t (
    [ 'orcid',                                 'zły format' ],
    [ 'https://orcid.org/0000-0002-1825-00977', 'zły format' ],
    [ '0000-0002-1825-009',                    'zły format' ],
    [ "0000-0002-1694-233\x{425}",             'zły format' ],
    [ '0000-0002-1825-0098',                   'zła cyfra kontrolna' ],
    [ '0000-0000-0000-0001',                   'numer spoza zakresu ORCID' ],
  )
{
    my $o = main::orcid( [ '024', "7 \x1Fa$t->[0]\x1F2orcid" ] );
    is $o->{blad}, $t->[1], "błędny ORCID: $t->[0]";
}
is main::orcid( [ '024', "7 \x1Fa0000\x{2011}0002\x{2011}1825\x{2011}0097\x1F2orcid" ] )->{numer}, '0000-0002-1825-0097',
  'łączniki typograficzne';
is main::orcid( [ '024', "7 \x1Fahttps://orcid.org/orcid-search/search?searchQuery=0000-0002-1825-0097\x1F2orcid" ] )->{numer},
  '0000-0002-1825-0097', 'adres wyszukiwarki';
is main::orcid( [ '024', "7 \x1Fahttps://isni.org/isni/0000000121032683\x1F2isni" ] ), undef, 'ISNI to nie ORCID';
is_deeply bledy( aut( [ '110', '2 $aInstytut' ], [ '024', "7 \$a$ORCID\$2orcid" ] ), 'AUT' ),
  ['024 a ORCID poza hasłem osobowym'], 'ORCID w 110';
is_deeply flagi(
    surowy( [ '001', 'a0000000000001' ], [ '008', 'x' ], [ '024', '7 $aorcid$2orcid' ], [ '100', '1 $aKowalski (1920)' ] ), 'AUT' ),
  [ '008 długość 008 1', '024 błędny ORCID 0', '100 cyfry w 100$a 1' ], 'a0: błędy ORCID do bazy, pozostałe tylko TSV';

# Ocena grup z tym samym ORCID
sub ocena (@osoby) {
    return main::ocena_grupy( map { main::czytaj_rekord( aut( map { [ $_->[0], "1 $_->[1]" ] } @$_ ), 'AUT' ) } @osoby );
}
is ocena( [ [ 100, '$aSzczepanik, Konrad' ] ], [ [ 100, '$aSzczepanik, Konrad$c(budownictwo)' ] ] ), 'prawdopodobny dublet', 'ta sama osoba';
is ocena( [ [ 100, '$aThusi, Xolani' ] ], [ [ 100, '$aXolani, Thusi' ] ] ), 'prawdopodobny dublet', 'odwrócona kolejność';
is ocena( [ [ 100, '$aNowak, Anna' ], [ 400, '$aKowalska, Anna' ] ], [ [ 100, '$aKowalska, Anna' ] ] ), 'prawdopodobny dublet', 'wariant z 400';
is ocena( [ [ 100, '$aGil, Patryk' ] ], [ [ 100, '$aKłosowska-Lasek, Rita' ] ] ), 'różne osoby', 'różne osoby';
is ocena( [ [ 100, '$aHoma, Tereza' ] ], [ [ 100, '$aKřížová, Tereza' ] ] ), 'niejasne', 'tylko imię';
is ocena( [ [ 100, '$aKubiś, Adam$d(1928-2024)' ] ], [ [ 100, '$aKubiś, Adam$d(1976- )' ] ] ), 'niejasne', 'różne lata urodzenia';

# Identyfikatory powtórzone między rekordami, także w różnych procesach
{
    my $kat = tempdir( CLEANUP => 1 );
    my %osoba = (
        1 => [ 'a1', "7 \$a$ORCID\$2orcid" ],
        2 => [ 'a1', '7 $a0000-0002-1694-233X$2orcid' ],
        3 => [ 'a0', '7 $a0000-0002-1825-0097$2doi' ],
        4 => [ 'a1', '7 $ahttp://viaf.org/viaf/77$2viaf' ],
        5 => [ 'a1', '7 $ahttps://viaf.org/viaf/77$2viaf' ],
        6 => [ 'a1', '7 $a0000-0000-0000-0001$2orcid' ],
        7 => [ 'a1', '7 $a0000-0000-0000-0001$2orcid' ],
    );
    open my $f, '>:raw', "$kat/dane.marc" or die $!;
    for my $n ( sort keys %osoba ) {
        print {$f} surowy(
            [ '001', sprintf '%s%012d', $osoba{$n}[0], $n ], [ '008', $F008 ], [ '009', "98$n" ],
            [ '024', $osoba{$n}[1] ], [ '040', '  $aWA N' ], [ '100', "1 \$aŻak, Jan$n" ] );
    }
    close $f;

    # Wpis 3 jest już w bazie i nadal aktualny, wpis 2 naprawiony
    my @otwarte = map { { bnid => $_, klucz => main::klucz( $_, '024', 'a', 'powtórzony ORCID' ) } }
      qw( a0000000000003 a1000000000002 );
    my $wpisy = {
        otwarte => \@otwarte,
        klucze  => { map { $_->{klucz} => 1 } @otwarte },
        rekordy => { map { $_->{bnid}  => 1 } @otwarte },
    };
    for my $procesy ( 1, 4 ) {
        my $tmp = "$kat/$procesy";
        mkdir $tmp;
        main::analizuj( "$kat/dane.marc", 'AUT', $tmp, $wpisy, $procesy );
        my $ile = main::powtorzone( "$kat/dane.marc", 'AUT', $tmp, $wpisy, $procesy, "$tmp/powtorzone.tsv" );
        is_deeply $ile, { ORCID => 1, VIAF => 1 }, "liczba grup, procesy: $procesy";
        my $czytaj = sub ($p) { local ( @ARGV, $/ ) = $p; <> };
        main::scal( "$tmp/b", map { "$tmp/bledy.$_" } 0 .. $procesy - 1 );
        is_deeply [ sort map { ( split /\t/ )[2] . ' ' . ( split /\t/ )[5] . ' ' . ( split /\t/ )[6] }
              grep {/powtórzony/} split /\n/, $czytaj->("$tmp/b") ],
          [
            'a0000000000003 powtórzony ORCID w bazie',
            'a1000000000001 powtórzony ORCID nowy',
            'a1000000000004 powtórzony VIAF tylko TSV',
            'a1000000000005 powtórzony VIAF tylko TSV',
          ],
          "błędy i stany, procesy: $procesy";
        like $czytaj->("$tmp/b"), qr/0000-0002-1825-0097, prawdopodobny dublet; także w: a0000000000003 \(Żak, Jan3\)/, 'szczegóły';
        like $czytaj->("$tmp/powtorzone.tsv"),
          qr/^ORCID\t0000-0002-1825-0097\tprawdopodobny dublet\ta0000000000003\t983\t200101\tWA N\tŻak, Jan3$/m, 'plik grup';
        my $wstaw = join '', map { $czytaj->("$tmp/wstaw.$_") } 0 .. $procesy - 1;
        is scalar( () = $wstaw =~ /powtórzony ORCID/g ), 1, 'do bazy tylko nowy wpis';
        is_deeply [ map { "$_->{bnid} $_->{powod}" } main::naprawione( $wpisy, $tmp, $procesy ) ],
          ['a1000000000002 błąd nie występuje'], 'zamykany tylko numer, który już się nie powtarza';
    }
}

# Blokada zamykania
is main::blokada( 10, 100, 1000, 1000 ), '', 'zamykanie dozwolone';
ok main::blokada( 10, 100, 1000, 0 ),   'blokada bez wcześniejszego przebiegu';
ok main::blokada( 10, 100, 900,  1000 ), 'blokada przy niepełnych danych';
ok main::blokada( 30, 100, 1000, 1000 ), 'blokada przy zbyt wielu zamknięciach';
is main::blokada( 19, 33, 1000, 1000 ), '', 'mało otwartych wpisów: bez progu 20%';
ok main::blokada( 11, 50, 1000, 1000 ),   'próg 20% działa od 50 wpisów';
ok main::blokada( 19, 33, 900,  1000 ),   'niepełne dane blokują zawsze';

done_testing;
