use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use DBNApp::Weryfikacja;

binmode $_, ':encoding(UTF-8)' for Test::More->builder->output, Test::More->builder->failure_output;

my $v = DBNApp::Weryfikacja->new( skrypt => "$FindBin::Bin/../../pk-daily-check.pl" );

my @warstwy = map { join ',', PerlIO::get_layers($_) } \*STDIN, \*STDOUT, \*STDERR;
ok $v->wczytaj, 'skrypt wczytany';
is_deeply [ map { join ',', PerlIO::get_layers($_) } \*STDIN, \*STDOUT, \*STDERR ], \@warstwy,
  'warstwy STDIN/STDOUT/STDERR bez zmian';

# Odpowiedź isoalma: wiersze zakończone \r\n, w 001 MMS, w 009 identyfikator BN
sub isoalma (@pola) {
    return join '', map {"$_\r\n"} 'LDR 00000nam a2200000 i 4500', '001     9912345678905606',
      '005     20261216110349.0', '008     201101s2020    pl            000 0 pol c',
      '009     b1000000000001', '040    _aWA N', '       _cWA N', '245 10 _aTytuł /', '       _cAutor.', @pola;
}
my %w = ( bnid => 'b1000000000001', mms => '9912345678905606' );

my ( $ldr, $lista ) = $v->parsuj( isoalma( '500    _aUwaga', '       _bdruga' ) );
is $ldr, '00000nam a2200000 i 4500', 'etykieta';
is_deeply [ map { $_->[0] } @$lista ], [qw( 001 005 008 009 040 245 500 )], 'kolejność pól';
is $lista->[0][1], 'b1000000000001',   '001 i 009 zamienione jak w zrzucie';
is $lista->[3][1], '9912345678905606', '009 to MMS';
is $lista->[6][1], "  \x1FaUwaga\x1Fbdruga", 'wskaźniki i podpola';

# Końcowe spacje w polach kontrolnych isoalma zapisuje jako ^
{
    my $f008 = '090529q2006    sp           |000 0 spa  ';
    ( my $iso = isoalma() ) =~ s/^008 {5}.*?\r$/"008     " . ( $f008 =~ s{ +\z}{ '^' x length $& }er ) . "\r"/me;
    my ( undef, $l ) = $v->parsuj($iso);
    is $l->[2][1], $f008, '008: ^ na końcu zamienione na spacje';
    my $d = { %w, tag => '008', code => '_', info => 'długość 008' };
    is $v->sprawdz( $d, $iso )->{stan}, 'naprawiony', 'długość 008 poprawna (40 ze spacjami na końcu)';
    ( my $eksp = $iso ) =~ s/spa\^\^/spa^^^/;
    is $v->sprawdz( $d, $eksp )->{stan}, 'naprawiony', 'długość 008: 41 ze spacją na końcu poprawne';
    ( my $zly = $iso ) =~ s/spa\^\^/spa^^^^/;
    is $v->sprawdz( $d, $zly )->{stan}, 'jest', 'długość 008 nadal 42';
}

my $r = $v->sprawdz( { %w, tag => '551', code => '_', info => 'tag spoza MARC' }, isoalma('551  7 _aPolska') );
is $r->{stan}, 'jest', 'błąd nadal występuje';
like $r->{rekord}, qr/^551  7 \$a Polska$/m, 'aktualny rekord jako tekst';
is $r->{f005}, '20261216110349.0', '005 z isoalma';

$r = $v->sprawdz( { %w, tag => '551', code => '_', info => 'tag spoza MARC' }, isoalma('651  7 _aPolska') );
is $r->{stan}, 'naprawiony', 'błąd poprawiony';

$r = $v->sprawdz( { %w, tag => '588', code => 'a', info => 'nietypowa spacja' }, isoalma("588    _aTekst\x{A0}z twardą spacją") );
is $r->{stan}, 'jest', 'niewłaściwy znak';
like $r->{rekord}, qr/Tekst\[U\+00A0\]z/, 'znak oznaczony w aktualnym rekordzie';

# Znak nowej linii w treści pola: isoalma dzieli wtedy wiersz
$r = $v->sprawdz( { %w, tag => '520', code => 'a', info => 'znak kontrolny' }, isoalma( '520 3  _aStreszczenie', '', 'Dalszy ciąg' ) );
is $r->{stan}, 'jest', 'znak kontrolny z podziału wiersza';

$r = $v->sprawdz( { %w, tag => '300', code => 'a', info => 'dolar w podpolu' }, isoalma('300    _a165 stron : $b ilustracje') );
is $r->{stan}, 'jest', 'dolar w podpolu';

# Pole dłuższe niż 9999 znaków nie psuje odczytu dalszych pól
$r = $v->sprawdz( { %w, tag => '551', code => '_', info => 'tag spoza MARC' },
    isoalma( '505 0  _a' . ( 'x' x 12000 ), '551  7 _aPolska' ) );
is $r->{stan}, 'jest', 'rekord z bardzo długim polem';

$r = $v->sprawdz( { %w, tag => '852', code => 'z', info => 'znak kontrolny' }, isoalma('852 01 _aBIB') );
is $r->{stan}, 'niesprawdzalny', 'pole zasobów';

is $v->sprawdz( { %w, tag => '551', code => '_', info => 'tag spoza MARC' }, '' )->{stan}, 'brak_rekordu', 'pusta odpowiedź';
$r = $v->sprawdz( { %w, bnid => 'b1000000000002', tag => '551', code => '_', info => 'tag spoza MARC' }, isoalma() );
is $r->{stan}, 'blad', 'inny rekord niż we wpisie';
like $r->{komunikat}, qr/inny rekord/, 'komunikat o innym rekordzie';
is $v->sprawdz( { %w, tag => '551', code => '_', info => 'tag spoza MARC' }, "<html>błąd serwera</html>" )->{stan}, 'blad',
  'nieczytelna odpowiedź';

# Pole 490 (z cyfrą 9, ale nie lokalne) da się sprawdzić
is $v->sprawdz( { %w, tag => '490', code => 'a', info => 'dolar w podpolu' }, isoalma('490 0  _aSeria $v 1') )->{stan}, 'jest',
  'pole 490 sprawdzane';

# AUT: w isoalma 001 to MMS, identyfikator BN w 035, brak 009, pola lokalne 9XX
sub isoalma_aut (@pola) {
    return join '', map {"$_\r\n"} 'LDR 00000nz  a2200000n  4500', '001     9812345678905606', '005     20261215133948.0',
      '008     261215n||aznnnaabn          |a aaa    |c', '035    _a(PL)a1000000000009', '040    _aPOZN M', @pola,
      '910    _aLokalne', '999    _a ';
}
my %a = ( bnid => 'a1000000000009', mms => '9812345678905606' );
( $ldr, $lista ) = $v->parsuj( isoalma_aut('100 1  _aKowalski, Jan'), 'AUT' );
is_deeply [ map { $_->[0] } @$lista ], [qw( 001 005 008 009 035 040 100 )], 'AUT: 009 dodane, 9XX usunięte';
is $lista->[0][1], 'a1000000000009',   'AUT: 001 z pola 035';
is $lista->[3][1], '9812345678905606', 'AUT: 009 to MMS';

$r = $v->sprawdz( { %a, tag => '100', code => 'a', info => 'cyfry w 100$a' }, isoalma_aut('100 0  _aSzymon (murator ; czynny ok. 1526-1528)') );
is $r->{stan}, 'jest', 'AUT: błąd nadal występuje';
like $r->{rekord}, qr/^001 a1000000000009$/m, 'AUT: aktualny rekord z identyfikatorem BN';
is $v->sprawdz( { %a, tag => '100', code => 'a', info => 'cyfry w 100$a' }, isoalma_aut('100 0  _aSzymon $c (murator)') )->{stan},
  'naprawiony', 'AUT: błąd poprawiony';
is $v->sprawdz( { %a, tag => '100', code => 'd', info => 'brak cyfr w 100$d' }, isoalma_aut('100 1  _aDunchad', '       _d(czynny w IX w.)') )->{stan},
  'jest', 'AUT: kontrola tylko dla AUT';
is $v->sprawdz( { %a, tag => '999', code => '_', info => 'pole bez alfanumerycznych' }, isoalma_aut() )->{stan}, 'niesprawdzalny',
  'AUT: pola lokalne 9XX';
is_deeply $v->sprawdz( { %a, tag => '024', code => 'a', info => 'powtórzony ORCID' },
    isoalma_aut( '024 7  _ahttps://orcid.org/0000-0002-1825-0097', '       _2orcid' ) )->{numery}, ['0000-0002-1825-0097'],
  'powtórzony ORCID: numery do sprawdzenia w pozostałych rekordach';
is $v->sprawdz( { %a, tag => '024', code => 'a', info => 'powtórzony ORCID' }, isoalma_aut() )->{stan}, 'naprawiony',
  'powtórzony ORCID: numer usunięty';
is $v->sprawdz( { %a, tag => '024', code => 'a', info => 'błędny ORCID' }, isoalma_aut( '024 7  _aorcid', '       _2orcid' ) )->{stan},
  'jest', 'błędny ORCID';
( my $a0 = isoalma_aut() ) =~ s/\(PL\)a1/(PL)a0/;
is $v->sprawdz( { %a, bnid => 'a0000000000009', tag => '024', code => 'a', info => 'błędny ORCID' }, $a0 )->{stan}, 'naprawiony',
  'AUT: rekord a0';
like $v->sprawdz( { %a, bnid => 'a1000000000008', tag => '100', code => 'a', info => 'cyfry w 100$a' }, isoalma_aut('100 1  _aX') )->{komunikat},
  qr/inny rekord/, 'AUT: inny rekord niż we wpisie';
like $v->sprawdz( { %a, tag => '100', code => 'a', info => 'cyfry w 100$a' }, "LDR 00000nz  a2200000n  4500\r\n001     98\r\n" )->{komunikat},
  qr/035/, 'AUT: brak identyfikatora w 035';

done_testing;
