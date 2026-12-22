use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Test::Mojo;
use File::Temp qw( tempdir );
use DBI;
use Crypt::Eksblowfish::Bcrypt qw( bcrypt en_base64 );

# Weryfikacja w aplikacji; isoalma zastąpiona trasą w samej aplikacji
my $dir = tempdir( CLEANUP => 1 );
my %db  = map { $_ => { dsn => "dbi:SQLite:dbname=$dir/$_.db" } } qw( dbn koha );
my $dbn  = DBI->connect( $db{dbn}{dsn},  '', '', { RaiseError => 1, sqlite_unicode => 1 } );
my $koha = DBI->connect( $db{koha}{dsn}, '', '', { RaiseError => 1, sqlite_unicode => 1 } );
$koha->do('CREATE TABLE borrowers (borrowernumber INT, userid TEXT, password TEXT, firstname TEXT, surname TEXT)');
$koha->do( 'INSERT INTO borrowers VALUES (?,?,?,?,?)', undef, 7, 'jan',
    bcrypt( 'tajne', '$2a$08$' . en_base64( join '', map { chr int rand 256 } 1 .. 16 ) ), 'Jan', 'Kowalski' );
$dbn->do( '
    CREATE TABLE dbn (
        id INTEGER PRIMARY KEY AUTOINCREMENT, bnid TEXT, mms TEXT, haslo TEXT, tworca TEXT,
        enter TEXT, tag TEXT, code TEXT, info TEXT, xml TEXT, insdate TEXT,
        reqdate TEXT, donedate TEXT, skipdate TEXT, lockbor INT
    )' );
my $ins = $dbn->prepare('INSERT INTO dbn (bnid,mms,haslo,tworca,enter,tag,code,info,insdate) VALUES (?,?,?,?,?,?,?,?,?)');
$ins->execute( 'b1000000000001', '9911', 'Tytuł', 'WA N', '201101', '551', '_', 'tag spoza MARC', '2026-12-17' );
$ins->execute( 'b1000000000002', '9922', 'Inny',  'WA N', '201101', '551', '_', 'tag spoza MARC', '2026-12-17' );
$ins->execute( 'a1000000000003', '9833', 'Hasło', 'WA N', '201101', '100', 'a', 'cyfry w 100$a',  '2026-12-17' );
$ins->execute( 'b1000000000004', '9944', 'Brak',  'WA N', '201101', '551', '_', 'tag spoza MARC', '2026-12-17' );
$ins->execute( 'b1000000000005', '9955', 'Popr.', 'WA N', '201101', '551', '_', 'tag spoza MARC', '2026-12-17' );
$ins->execute( 'b1000000000006', '9966', 'Cudzy', 'WA N', '201101', '551', '_', 'tag spoza MARC', '2026-12-17' );
$dbn->do('UPDATE dbn SET lockbor = 8 WHERE id = 6');

# Powtórzony ORCID (id 7-10): numer w ostatniej cyfrze MMS 970x; dane grup z pliku skryptu
my %ORCID = ( A => '0000-0002-1825-0097', B => '0000-0002-1694-233X' );
my %AKTUALNE = ( 9701 => 'A', 9702 => 'A', 9703 => 'B', 9704 => '', 9705 => 'B', 9706 => 'B' );
$ins->execute( "a000000000970$_", "970$_", "Osoba $_", 'WA N', '201101', '024', 'a', 'powtórzony ORCID', '2026-12-17' ) for 1, 3, 4, 5;
{
    require File::Path;
    File::Path::make_path("$dir/kontrola/2026-12-21");
    open my $f, '>:encoding(UTF-8)', "$dir/kontrola/2026-12-21/AUT-powtorzone.tsv" or die $!;
    my $w = sub ( $n, $i ) {
        say {$f} join "\t", 'ORCID', $ORCID{$n}, 'różne osoby', "a000000000970$i", "970$i", 201101, 'WA N', "Osoba $i";
    };
    $w->( 'A', $_ ) for 1, 2;
    $w->( 'B', $_ ) for 3, 4;
    say {$f} join "\t", 'ORCID', '0000-0001-5000-0007', 'niejasne', "a000000000970$_", $_ == 7 ? 9922 : "970$_", 201101, 'WA N', "Osoba $_" for 5, 7;
    close $f;
}

my $t = Test::Mojo->new( DBNApp => { secrets => ['test'], db => \%db, isoalma_url => '/test-isoalma?mmsid=', kontrola => "$dir/kontrola" } );
$t->app->ua->server->app( $t->app );    # względne adresy trafiają do samej aplikacji
my %pobrania;
$t->app->routes->get('/test-isoalma')->to( cb => sub ($c) {
    my $mms = $c->param('mmsid');
    $pobrania{$mms}++;
    return $c->render( text => 'awaria', status => 500 ) if $mms eq '9922';
    return $c->render( text => '' ) if $mms eq '9944';
    if ( defined( my $n = $AKTUALNE{$mms} ) ) {
        $c->res->headers->content_type('text/plain; charset=UTF-8');
        my $numer = $mms eq '9705' ? '0000-0001-5000-0007' : $ORCID{$n};
        return $c->render( text => join '', map {"$_\r\n"} 'LDR 00000nz  a2200000n  4500', "001     $mms",
            '008     261215n||aznnnaabn          |a aaa    |c', $numer ? ( "024 7  _ahttps://orcid.org/$numer", '       _2orcid' ) : (),
            "035    _a(PL)a000000000$mms", '100 1  _aOsoba' );
    }
    $c->res->headers->content_type('text/plain; charset=UTF-8');
    return $c->render( text => join '', map {"$_\r\n"} 'LDR 00000nz  a2200000n  4500', "001     $mms",
        '008     261215n||aznnnaabn          |a aaa    |c', '035    _a(PL)a1000000000003', '040    _aWA N',
        '100 0  _aSzymon (murator ; czynny ok. 1526-1528)' ) if $mms eq '9833';
    my $bnid = 'b100000000000' . substr( $mms, -1 );
    $c->res->headers->content_type('text/plain; charset=UTF-8');
    $c->render( text => join '', map {"$_\r\n"} 'LDR 00000nam a2200000 i 4500', "001     $mms", '005     20261216110349.0',
        '008     201101s2020    pl            000 0 pol c', "009     $bnid", '040    _aWA N', '245 10 _aTytuł',
        $mms =~ /^99[56]/ ? '651  7 _aPolska' : '551  7 _aPolska' );
} );

$t->get_ok('/zgloszenia/weryfikuj/1')->status_is(302);    # bez logowania
$t->get_ok('/login');
$t->post_ok( '/login' => form =>
      { login => 'jan', haslo => 'tajne', csrf_token => $t->tx->res->dom->at('input[name=csrf_token]')->val } );

# Miejsce na wynik tylko przy rekordach BIB
$t->get_ok('/zgloszenia/triage?limit=20')->element_count_is( '.weryfikacja[data-url]', 9 )
  ->element_exists('.weryfikacja[data-url="/zgloszenia/weryfikuj/1"]')
  ->element_exists('.weryfikacja[data-url="/zgloszenia/weryfikuj/3"]');

$t->get_ok('/zgloszenia/weryfikuj/1')->status_is(200)->text_like( '.weryfikacja-wynik.jest' => qr/nadal występuje/ )
  ->content_like(qr/551  7 \$a Polska/)->content_like(qr/005: 20261216110349\.0/)->element_exists_not('html');
$t->get_ok('/zgloszenia/weryfikuj/1')->status_is(200);
is $pobrania{9911}, 1, 'drugie wyświetlenie z pamięci, bez ponownego pobrania';

$t->get_ok('/zgloszenia/weryfikuj/2')->status_is(200)->text_like( '.weryfikacja-wynik.nieznany' => qr/Nie udało się pobrać/ );
$t->get_ok('/zgloszenia/weryfikuj/2');
is $pobrania{9922}, 2, 'błędu pobierania nie zapamiętujemy';

$t->get_ok('/zgloszenia/weryfikuj/4')->status_is(200)->text_like( '.weryfikacja-wynik' => qr/Rekordu nie ma w katalogu/ );
$t->get_ok('/zgloszenia/weryfikuj/3')->status_is(200)->text_like( '.weryfikacja-wynik.jest' => qr/nadal występuje/ )
  ->content_like(qr/001 a1000000000003/);
$t->get_ok('/zgloszenia/weryfikuj/999')->status_is(404);

# Powtórzony ORCID: sprawdzane są także pozostałe rekordy z grupy
$t->get_ok('/zgloszenia/triage?limit=20&info=powtórzony ORCID')->element_count_is( 'details.grupa', 4 )
  ->text_like( 'details.grupa li a' => qr/^a000000000970/ );
$t->get_ok('/zgloszenia/weryfikuj/7')->text_like( '.weryfikacja-wynik.jest' => qr/0000-0002-1825-0097 ma też rekord a0000000009702 \(Osoba 2\)/ );
$t->get_ok('/zgloszenia/weryfikuj/8')->text_like( '.weryfikacja-wynik.naprawiony' => qr/nie ma już w pozostałych/ )
  ->element_exists('button.zamknij-naprawione');
$t->get_ok('/zgloszenia/weryfikuj/9')->text_like( '.weryfikacja-wynik.naprawiony' => qr/Błędu już nie ma/ );
$t->get_ok('/zgloszenia/weryfikuj/10')->text_like( '.weryfikacja-wynik.nieznany' => qr/Nie udało się sprawdzić pozostałych/ )
  ->element_exists_not('button.zamknij-naprawione');

# Zamykanie naprawionych: przycisk tylko, gdy błędu nie ma
$t->get_ok('/zgloszenia/weryfikuj/1')->element_exists_not('button.zamknij-naprawione');
$t->get_ok('/zgloszenia/weryfikuj/5')->text_like( '.weryfikacja-wynik.naprawiony' => qr/Błędu już nie ma/ )
  ->element_exists('button.zamknij-naprawione[data-url="/zgloszenia/zamknij/5"]');
my $csrf = $t->tx->res->dom->at('button.zamknij-naprawione')->attr('data-csrf');
$t->get_ok('/zgloszenia/weryfikuj/4')->element_exists('button.zamknij-naprawione');

$t->post_ok('/zgloszenia/zamknij/5')->status_is(403);
is $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 5'), undef, 'bez CSRF nie zamyka';

$t->post_ok( '/zgloszenia/zamknij/5' => form => { csrf_token => $csrf } )->status_is(200)
  ->text_is( '.zamknieto' => 'Zamknięto jako naprawiony.' )->element_exists_not('button.zamknij-naprawione');
ok $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 5'), 'wpis zamknięty (donedate)';
$t->post_ok( '/zgloszenia/zamknij/8' => form => { csrf_token => $csrf } )->text_is( '.zamknieto' => 'Zamknięto jako naprawiony.' );
$t->post_ok( '/zgloszenia/zamknij/7' => form => { csrf_token => $csrf } )->text_like( '.nie-zamknieto' => qr/Nie zamknięto/ );
$t->post_ok( '/zgloszenia/zamknij/10' => form => { csrf_token => $csrf } )->text_like( '.nie-zamknieto' => qr/Nie zamknięto/ );
is $dbn->selectrow_array('SELECT lockbor FROM dbn WHERE id = 5'), undef, 'lockbor bez zmian';
$t->post_ok( '/zgloszenia/zamknij/5' => form => { csrf_token => $csrf } )->text_like( '.nie-zamknieto' => qr/był już zamknięty/ );
$t->get_ok('/zgloszenia/weryfikuj/5')->element_exists_not('button.zamknij-naprawione');

# Błąd nadal jest: serwer nie zamyka, nawet gdy zapytanie wysłano ręcznie
$t->post_ok( '/zgloszenia/zamknij/1' => form => { csrf_token => $csrf } )->status_is(200)
  ->text_like( '.nie-zamknieto' => qr/Nie zamknięto: Błąd nadal występuje/ );
is $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 1'), undef, 'wpis z błędem nie zamknięty';
$t->post_ok( '/zgloszenia/zamknij/2' => form => { csrf_token => $csrf } )->text_like( '.nie-zamknieto' => qr/Nie udało się pobrać/ );
is $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 2'), undef, 'bez rekordu z isoalma nie zamyka';

# Rekordu nie ma w katalogu: można zamknąć; wpis innej osoby: nie
$t->post_ok( '/zgloszenia/zamknij/4' => form => { csrf_token => $csrf } )->text_is( '.zamknieto' => 'Zamknięto jako naprawiony.' );
$t->post_ok( '/zgloszenia/zamknij/6' => form => { csrf_token => $csrf } )->text_like( '.nie-zamknieto' => qr/inną osobę/ );
is $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 6'), undef, 'cudzy wpis nie zamknięty';
$t->post_ok( '/zgloszenia/zamknij/3' => form => { csrf_token => $csrf } )->text_like( '.nie-zamknieto' => qr/nadal występuje/ );

# Ogólny formularz akcji nie przyjmuje zamykania bez weryfikacji
$t->get_ok('/zgloszenia/triage');
$t->post_ok( '/zgloszenia/akcja' => form => { akcja => 'zamknij', id => 1, csrf_token => $csrf } )->status_is(302);
is $dbn->selectrow_array('SELECT donedate FROM dbn WHERE id = 1'), undef, 'akcja zamknij niedostępna w formularzu';

done_testing;
