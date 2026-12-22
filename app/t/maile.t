use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use File::Temp qw( tempdir );
use Mojo::File qw( path );
use Mojo::Util qw( url_unescape decode encode );
binmode $_, ':encoding(UTF-8)' for Test::More->builder->output, Test::More->builder->failure_output;
use DBNApp::Maile;

my $m = DBNApp::Maile->new( katalog => "$FindBin::Bin/../maile" );

is $m->plik('cyfry w 100$a'),           'cyfry-w-100-a',           'nazwa pliku z $';
is $m->plik('błędne kodowanie znaków'), 'bledne-kodowanie-znakow', 'nazwa pliku bez polskich liter';

# Każdy typ błędu z pk-daily-check.pl ma własny szablon
open my $f, '<:encoding(UTF-8)', "$FindBin::Bin/../../pk-daily-check.pl" or die $!;
my $skrypt = do { local $/; <$f> };
my ($lista) = $skrypt =~ /my %INFO_BAZY = \((.*?)\n\);/s;
my %typy = map { $_ => 1 } $lista =~ /'([^']+)'/g;
ok scalar( keys %typy ) >= 15, 'odczytano typy błędów ze skryptu';
for my $info ( sort keys %typy ) {
    ok -f path( $m->katalog, $m->plik($info) . '.txt' ), "szablon dla: $info";
    unlike $m->przygotuj( { bnid => 'b1', haslo => 'T', tag => '245', code => 'a', info => $info, enter => '261201' }, "245 10 \$a T", 'X' )->{tresc} // '',
      qr/^---/m, "bez separatora w mailu pojedynczym: $info";
    like $m->przygotuj( { bnid => 'b1', haslo => 'T', tag => '245', code => 'a', info => $info, enter => '261201' },
        "040    \$a WA N \$c WA N\n245 10 \$a T", 'X' )->{tresc} // '',
      qr/\n\nPole 040 rekordu:\n040    \$a WA N \$c WA N\n\n/, "pole 040 pod polami z błędem: $info";
}

my $rekord = join "\n",
  'LDR 00000nam a2200000 i 4500',
  '008 261201s2026    pl            000 0 pol  ',
  '245 10 $a Tytuł[U+00A0]z twardą spacją[U+200B] / $c Autor.',
  '700 1  $a Kowalski, Jan $d 1900-1980',
  '700 1  $a Nowak, Anna $d 1950- $d 1951-';

my $w = { bnid => 'b1000000000001', mms => '99', haslo => 'Tytuł', tag => '245', code => 'a', info => 'nietypowa spacja' };
my $r = $m->przygotuj( $w, $rekord, 'Jan Kowalski' );
is $r->{temat}, 'nietypowa spacja w treści pola', 'temat';
like $r->{tresc}, qr/^Dzień dobry,/, 'początek treści';
like $r->{tresc}, qr/w rekordzie bibliograficznym b1000000000001 \(Tytuł\)/, 'opis rekordu';
like $r->{tresc}, qr/Znaki: U\+00A0 \(twarda spacja\), U\+200B \(spacja o zerowej szerokości\)\./, 'nazwy znaków';
like $r->{tresc}, qr/Jan Kowalski\n\z/, 'podpis';
ok $r->{wlasny}, 'własny szablon';
is $r->{do}, 'b.systemowy@bn.org.pl', 'adresat';
my ($body) = $r->{mailto} =~ /&body=(.*)/;
is decode( 'UTF-8', url_unescape($body) ), $r->{tresc}, 'mailto z treścią w UTF-8';

unlike $r->{tresc}, qr/Pole 040/, 'bez 040, gdy rekord go nie ma';
$r = $m->przygotuj( { %$w, tag => '040', code => 'b', info => 'nietypowa spacja' }, "040    \$a WA N \$b pol[U+00A0]\n245 10 \$a T", 'X' );
unlike $r->{tresc}, qr/Pole 040 rekordu/, 'błąd w 040: pole wypisane raz, jako pole z błędem';
like $r->{tresc}, qr/^040    \$a WA N \$b pol\[U\+00A0\]$/m, 'błąd w 040: pole z błędem';

$r = $m->przygotuj( { %$w, tag => '700', code => 'd', info => 'wielokrotne podpole' }, $rekord, 'X' );
like $r->{tresc},   qr/Nowak/,    'pole z powtórzonym podpolem';
unlike $r->{tresc}, qr/Kowalski/, 'bez pól, których błąd nie dotyczy';

# Powtórzony ORCID: tylko pole z ORCID (bez VIAF) i pozostałe rekordy z grupy
{
    require DBNApp::Powtorzone;
    my $kat = tempdir( CLEANUP => 1 );
    path( $kat, $_ )->make_path for qw( 2026-12-20 2026-12-21 2026-12-22-proba );
    my $zapisz = sub ( $dzien, @w ) {
        path( $kat, $dzien, 'AUT-powtorzone.tsv' )->spurt( encode( 'UTF-8', join '', map { join( "\t", @$_ ) . "\n" } @w ) );
    };
    my $nr = '0000-0002-1825-0097';
    $zapisz->( '2026-12-20', map { [ 'ORCID', $nr, 'stare', $_, 98, 200101, 'WA N', 'X' ] } qw( a1000000000001 a1000000000009 ) );
    $zapisz->( '2026-12-21', [ 'ORCID', $nr, 'różne osoby', 'a1000000000001', 981, 200101, 'WA N', 'Gil, Patryk' ],
        [ 'ORCID', $nr, 'różne osoby', 'a0000000000002', 982, 200101, 'KR U', 'Żak, Rita' ],
        [ 'ISSN', '1234-5678', '', 'a1000000000001', 981, 200101, 'WA N', 'Seria' ] );
    $zapisz->( '2026-12-22-proba', [ 'ORCID', $nr, 'próba', 'a1000000000001', 981, 200101, 'WA N', 'Y' ] );
    my $p = DBNApp::Powtorzone->new( katalog => $kat );
    is $p->dzien, '2026-12-21', 'ostatni pełny przebieg';
    my @g = $p->grupy('a1000000000001');
    is scalar @g, 1, 'tylko grupy ORCID';
    is_deeply $g[0], { numer => $nr, ocena => 'różne osoby', inne => [ { bnid => 'a0000000000002', mms => 982, tworca => 'KR U', haslo => 'Żak, Rita' } ] },
      'grupa bez samego rekordu';

    my $mo = DBNApp::Maile->new( katalog => "$FindBin::Bin/../maile", powtorzone => $p );
    my $t = $mo->przygotuj( { bnid => 'a1000000000001', haslo => 'Gil, Patryk', tag => '024', code => 'a', info => 'powtórzony ORCID' },
        "024 7  \$a http://viaf.org/viaf/1 \$2 viaf\n024 7  \$a https://orcid.org/$nr \$2 orcid\n040    \$a WA N", 'X' )->{tresc};
    like $t,   qr/Pozostałe rekordy z ORCID $nr:\na0000000000002 Żak, Rita\n/, 'lista pozostałych rekordów';
    unlike $t, qr/viaf/, 'bez pola z VIAF';
    is( DBNApp::Powtorzone->new( katalog => "$kat/brak" )->dzien, undef, 'brak wyników' );
}

# Dolar w podpolu: pole w postaci XML z oznaczonym podpolem, tylko wystąpienia z błędem
my $xml = <<'XML';
<record xmlns="http://www.loc.gov/MARC21/slim">
  <leader>00000nam a2200000 i 4500</leader>
  <datafield tag="300" ind1=" " ind2=" "><subfield code="a">165 stron : $b ilustracje ; $c 20 cm.</subfield></datafield>
  <datafield tag="300" ind1=" " ind2=" "><subfield code="a">Inny opis bez błędu</subfield></datafield>
</record>
XML
$r = $m->przygotuj( { %$w, tag => '300', code => 'a', info => 'dolar w podpolu', xml => $xml }, '', 'X' );
like $r->{tresc}, qr/w treści podpola 300\$a występują ciągi „\$b”, „\$c”/, 'opis błędu';
like $r->{tresc}, qr{<datafield tag="300" ind1=" " ind2=" ">\n  <subfield code="a">165 stron : \$b ilustracje ; \$c 20 cm\.</subfield>   <--\n</datafield>},
  'pole jako XML z oznaczonym podpolem';
unlike $r->{tresc}, qr/Inny opis/, 'bez wystąpień pola bez błędu';

# Brak szablonu -> domyślny; błąd w szablonie -> komunikat zamiast wyjątku
my $dir = tempdir( CLEANUP => 1 );
path( $dir, '_domyslny.txt' )->spurt( encode( 'UTF-8', "Temat: Ogólny <%= \$w->{info} %>\n\nTreść\n" ) );
path( $dir, 'zepsuty.txt' )->spurt( encode( 'UTF-8', "Temat: x\n\n<%= nie_ma_takiej_funkcji() %>\n" ) );
path( $dir, 'bez-tematu.txt' )->spurt( encode( 'UTF-8', "Dzień dobry\n" ) );
my $m2 = DBNApp::Maile->new( katalog => $dir, adres => 'ktos@example.org' );
$r = $m2->przygotuj( { %$w, info => 'nowy błąd' }, $rekord, 'X' );
is $r->{temat}, 'Ogólny nowy błąd', 'szablon domyślny';
ok !$r->{wlasny}, 'oznaczony jako domyślny';
is $r->{do}, 'ktos@example.org', 'adresat z konfiguracji';
like $m2->przygotuj( { %$w, info => 'zepsuty' },    $rekord, 'X' )->{blad}, qr/Błąd w szablonie/, 'błąd w szablonie';
like $m2->przygotuj( { %$w, info => 'bez tematu' }, $rekord, 'X' )->{blad}, qr/Temat:/,          'brak tematu';

done_testing;
