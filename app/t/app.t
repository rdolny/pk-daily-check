use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Test::Mojo;
use File::Temp qw( tempdir );
use DBI;
use Crypt::Eksblowfish::Bcrypt qw( bcrypt en_base64 );

my $dir  = tempdir( CLEANUP => 1 );
my %db   = map { $_ => { dsn => "dbi:SQLite:dbname=$dir/$_.db" } } qw( dbn koha );
my $dbn  = DBI->connect( $db{dbn}{dsn},  '', '', { RaiseError => 1, sqlite_unicode => 1 } );
my $koha = DBI->connect( $db{koha}{dsn}, '', '', { RaiseError => 1, sqlite_unicode => 1 } );

$koha->do('CREATE TABLE borrowers (borrowernumber INT, userid TEXT, password TEXT, firstname TEXT, surname TEXT)');
my $hash = bcrypt( 'tajne', '$2a$08$' . en_base64( join '', map { chr int rand 256 } 1 .. 16 ) );
$koha->do( 'INSERT INTO borrowers VALUES (?,?,?,?,?)', undef, 7,  'jan',  $hash, 'Jan', 'Kowalski' );
$koha->do( 'INSERT INTO borrowers VALUES (?,?,?,?,?)', undef, 8,  'anna', $hash, 'Anna', 'Nowak' );

$dbn->do( '
    CREATE TABLE dbn (
        id INTEGER PRIMARY KEY AUTOINCREMENT, bnid TEXT, mms TEXT, haslo TEXT, tworca TEXT,
        enter TEXT, tag TEXT, code TEXT, info TEXT, xml TEXT, insdate TEXT,
        reqdate TEXT, donedate TEXT, skipdate TEXT, lockbor INT
    )' );
my $xml = <<'XML';
<record xmlns="http://www.loc.gov/MARC21/slim">
  <leader>00000nz  a2200000n  4500</leader>
  <controlfield tag="001">a0000001234567</controlfield>
  <datafield tag="100" ind1="1" ind2=" "><subfield code="a">Kowalski, Jan</subfield><subfield code="d">1900-1980</subfield></datafield>
  <datafield tag="100" ind1="1" ind2=" "><subfield code="a">Kowalski, Jan</subfield></datafield>
</record>
XML
my $ins = $dbn->prepare('INSERT INTO dbn (bnid,mms,haslo,tworca,enter,tag,code,info,xml,insdate) VALUES (?,?,?,?,?,?,?,?,?,?)');
$ins->execute( 'a0000001234567', '9810000000005606', 'Kowalski, Jan', 'WA N', '261201', '100', '', 'wielokrotne niepowtarzalne', $xml, '2026-12-17' );
$ins->execute( 'b0000009876543', '9910000000005606', 'Żółć',           'KR U', '261202', '245', 'a', "nietypowa spacja", undef, '2026-12-17' );
$ins->execute( 'b0000005555555', '9920000000005606', 'Abc',            'KR U', '261203', '650', 'a', "dolar w podpolu",  undef, '2026-12-18' );

my $t = Test::Mojo->new( DBNApp => { secrets => ['test'], db => \%db } );

# Bez logowania: przekierowanie do formularza
$t->get_ok('/')->status_is(302)->header_like( Location => qr{/login$} );
$t->get_ok('/zgloszenia/triage')->status_is(302);

# Logowanie wymaga tokenu CSRF
$t->post_ok( '/login' => form => { login => 'jan', haslo => 'tajne' } )->status_is(403);
$t->get_ok('/login')->status_is(200)->element_exists('input[name=csrf_token]');
my $csrf = $t->tx->res->dom->at('input[name=csrf_token]')->val;
$t->post_ok( '/login' => form => { login => 'jan', haslo => 'złe', csrf_token => $csrf } )->status_is(401)
  ->content_like(qr/Nieprawidłowy/);
$t->post_ok( '/login' => form => { login => 'jan', haslo => 'tajne', csrf_token => $csrf } )->status_is(302);

# Lista
$t->get_ok('/zgloszenia/triage?limit=20')->status_is(200)->content_like(qr/Jan Kowalski/)->text_like( '.licznik' => qr/3/ )
  ->element_count_is( 'article.wpis', 3 )->content_like(qr/\$a Kowalski, Jan \$d 1900-1980/);
$t->text_is( 'select[name=info] option[value="dolar w podpolu"]' => 'dolar w podpolu (1/1)', 'błąd: triage/wszystkie' );
$dbn->do(q{UPDATE dbn SET skipdate='2026-12-18' WHERE info='dolar w podpolu'});
$t->get_ok('/zgloszenia/triage?limit=20')
  ->text_is( 'select[name=info] option[value="dolar w podpolu"]' => 'dolar w podpolu (0/1)', 'pominięty: poza triage, w sumie' );
$dbn->do(q{UPDATE dbn SET skipdate=NULL WHERE info='dolar w podpolu'});
$t->get_ok(q{/zgloszenia/triage?mail=1&info=wielokrotne+niepowtarzalne})->status_is(200)
  ->element_exists(q{details.mail[open]})
  ->text_is( q{details.mail p span.kopiuj} => q{b.systemowy@bn.org.pl} )
  ->content_like(qr/niepowtarzalne pole powielone w rekordzie/)
  ->content_like(qr/pole 100 występuje wielokrotnie/)
  ->content_like(qr/Jan Kowalski\s*<\/pre>/)
  ->element_exists(q{details.mail a[href^="mailto:b.systemowy@bn.org.pl?subject="]});
$t->get_ok('/zgloszenia/nieznany')->status_is(404);
$t->get_ok('/zgloszenia/triage?typ=')->status_is(200)->element_count_is( 'article.wpis', 1, 'domyślnie 1 wpis na stronie' )
  ->element_exists('select[name=limit] option[selected]:first-child');

# Filtry
$t->get_ok('/zgloszenia/triage?typ=b&limit=20')->element_count_is( 'article.wpis', 2 );
$t->get_ok('/zgloszenia/triage?info=dolar+w+podpolu')->element_count_is( 'article.wpis', 1 );
$t->get_ok('/zgloszenia/triage?bez=dolar+w+podpolu&bez=nietypowa+spacja')->element_count_is( 'article.wpis', 1 );
$t->get_ok('/zgloszenia/triage?f_haslo=%25ó%25')->element_count_is( 'article.wpis', 1 )->content_like(qr/Żółć/);
$t->get_ok("/zgloszenia/triage?f_haslo=x'%20OR%201=1%20--")->status_is(200)->element_count_is( 'article.wpis', 0 );
$t->get_ok('/zgloszenia/triage?sort=haslo;DROP%20TABLE%20dbn&limit=1&offset=1')->status_is(200)
  ->element_count_is( 'article.wpis', 1 )->content_like(qr/Kowalski/);

# Filtry zapamiętane w sesji: zakładka bez parametrów dostaje ostatnie filtry
$t->get_ok('/zgloszenia/triage?typ=b&bez=dolar+w+podpolu&limit=5&offset=1')->status_is(200)
  ->element_exists('a[href="/zgloszenia/wybrane?typ=b&bez=dolar+w+podpolu&limit=5"]');
$t->get_ok('/zgloszenia/wybrane')->status_is(302)
  ->header_is( Location => '/zgloszenia/wybrane?typ=b&bez=dolar+w+podpolu&limit=5' );
$t->get_ok('/zgloszenia/triage')->status_is(302);
$t->get_ok('/zgloszenia/triage?typ=b&bez=dolar+w+podpolu&limit=5')->element_count_is( 'article.wpis', 1 )
  ->element_exists('select[name=typ] option[value=b][selected]')
  ->element_exists('select[name=limit] option[selected]:not([value])');
$t->get_ok('/zgloszenia/triage?typ=a')->status_is(200);
$t->get_ok('/zgloszenia/triage')->header_is( Location => '/zgloszenia/triage?typ=a' );
$t->get_ok('/zgloszenia/triage?wyczysc=1')->status_is(302)->header_is( Location => '/zgloszenia/triage' );
$t->get_ok('/zgloszenia/triage')->status_is(200)->element_count_is( 'article.wpis', 1 )
  ->element_exists('a[href="/zgloszenia/wybrane"]');

# Akcje
# Triage: oznaczenie jako zgłoszony (wpis wybrany i z datą zgłoszenia)
$t->get_ok('/zgloszenia/triage?limit=20')->element_exists('#akcje button[name=akcja][value=zglos]')
  ->text_is( '#akcje button[name=akcja][value=zglos]' => 'Oznacz zaznaczone jako zgłoszone' )
  ->element_exists('button[name=wiersz][value="3:zglos"]');
{
    my $csrf = $t->tx->res->dom->at('#akcje input[name=csrf_token]')->val;
    $t->post_ok( '/zgloszenia/akcja' => form => { wiersz => '3:zglos', csrf_token => $csrf } )->status_is(302);
    my ( $lock, $req ) = $dbn->selectrow_array('SELECT lockbor, reqdate FROM dbn WHERE id = 3');
    ok $lock && $req, 'zgłoszony z triage: lockbor i reqdate';
    $dbn->do('UPDATE dbn SET lockbor = NULL, reqdate = NULL WHERE id = 3');
    $t->get_ok('/zgloszenia/triage?wyczysc=1');
}
$t->get_ok('/zgloszenia/triage');
$csrf = $t->tx->res->dom->at('#akcje input[name=csrf_token]')->val;
$t->post_ok( '/zgloszenia/akcja' => form => { akcja => 'wybierz', id => [ 1, 2 ] } )->status_is(302);
is $dbn->selectrow_array('SELECT COUNT(*) FROM dbn WHERE lockbor IS NOT NULL'), 0, 'bez CSRF nic się nie zmienia';

$t->post_ok( '/zgloszenia/akcja' => form =>
      { akcja => 'wybierz', id => [ 1, 2 ], csrf_token => $csrf, wroc => '/zgloszenia/triage?typ=b' } )
  ->status_is(302)->header_is( Location => '/zgloszenia/triage?typ=b' );
is $dbn->selectrow_array('SELECT COUNT(*) FROM dbn WHERE lockbor = 7'), 2, 'wybrane dwa wpisy';
$t->get_ok('/zgloszenia/wybrane')->element_count_is( 'article.wpis', 1 )->text_like( '.stronicowanie span' => qr/z 2/ )->content_like(qr/Wybrano: 2 z 2/);

$t->post_ok( '/zgloszenia/akcja' => form => { wiersz => '1:zgloszone', csrf_token => $csrf, wroc => 'https://zly.example/' } )
  ->status_is(302)->header_is( Location => '/zgloszenia/triage' );
ok $dbn->selectrow_array('SELECT reqdate FROM dbn WHERE id = 1'), 'zgłoszone ma datę';
$t->get_ok('/zgloszenia/zgloszone')->element_count_is( 'article.wpis', 1 );

$t->post_ok( '/zgloszenia/akcja' => form => { wiersz => '1:zrobione', csrf_token => $csrf } );
$t->get_ok('/zgloszenia/zrobione')->element_count_is( 'article.wpis', 1 );

$t->post_ok( '/zgloszenia/akcja' => form => { wiersz => '2:zwroc', csrf_token => $csrf } );
is $dbn->selectrow_array('SELECT lockbor FROM dbn WHERE id = 2'), undef, 'zwrócony do triage';

# Drugi użytkownik nie zmienia cudzych wpisów
my $t2 = Test::Mojo->new( DBNApp => { secrets => ['test'], db => \%db } );
$t2->get_ok('/login');
my $csrf2 = $t2->tx->res->dom->at('input[name=csrf_token]')->val;
$t2->post_ok( '/login' => form => { login => 'anna', haslo => 'tajne', csrf_token => $csrf2 } );
$t2->get_ok('/zgloszenia/triage');
$csrf2 = $t2->tx->res->dom->at('#akcje input[name=csrf_token]')->val;
$t2->post_ok( '/zgloszenia/akcja' => form => { wiersz => '1:wyczysc', csrf_token => $csrf2 } );
ok $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 1'), 'cudzy wpis bez zmian';
$t2->post_ok( '/zgloszenia/akcja' => form => { wiersz => '1:usun', csrf_token => $csrf2 } );
is $dbn->selectrow_array('SELECT COUNT(*) FROM dbn WHERE id = 1'), 1, 'cudzego wpisu nie można usunąć';
$t2->post_ok( '/zgloszenia/akcja' => form => { wiersz => '3:usun', csrf_token => $csrf2 } );
is $dbn->selectrow_array('SELECT COUNT(*) FROM dbn WHERE id = 3'), 0, 'wolny wpis usunięty';

# Wylogowanie
$t->post_ok('/logout')->status_is(302);
$t->get_ok('/zgloszenia/triage')->status_is(302);

done_testing;
