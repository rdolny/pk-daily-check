use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Test::Mojo;
use File::Temp qw( tempdir );
use DBI;
use Crypt::Eksblowfish::Bcrypt qw( bcrypt en_base64 );

# Aplikacja za Apache pod /dbn/ (ProxyPass /dbn/ http://127.0.0.1:8090/dbn/): żądania
# przychodzą z prefiksem, a adresy w odpowiedziach muszą go mieć.
my $dir  = tempdir( CLEANUP => 1 );
my %db   = map { $_ => { dsn => "dbi:SQLite:dbname=$dir/$_.db" } } qw( dbn koha );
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
$dbn->do( q{INSERT INTO dbn (bnid,mms,haslo,tworca,tag,code,info,insdate) VALUES ('b1000000000001','991','T','WA N','245','a','dolar w podpolu','2026-12-01')} );

my $log = "$dir/app.log";
my $t   = Test::Mojo->new( DBNApp => { secrets => ['test'], db => \%db, prefiks => '/dbn', log => $log, log_level => 'info' } );

$t->get_ok('/dbn/')->status_is(302)->header_is( Location => '/dbn/login' );
$t->get_ok('/dbn')->status_is(302)->header_is( Location => '/dbn/login' );
$t->get_ok('/login')->status_is(200, 'bez prefiksu też działa (ProxyPass obcinający ścieżkę)');
$t->get_ok('/dbn/login')->status_is(200)
  ->element_exists('form[action="/dbn/login"]')
  ->element_exists('link[href="/dbn/dbn.css"]');
my $csrf = $t->tx->res->dom->at('input[name=csrf_token]')->val;
$t->post_ok( '/dbn/login' => form => { login => 'jan', haslo => 'tajne', csrf_token => $csrf } )->status_is(302)
  ->header_like( Location => qr{^/dbn/?$} );
like $t->tx->res->headers->set_cookie, qr/path=\/dbn(;|$)/i, 'ciasteczko tylko dla /dbn';

$t->get_ok('/dbn/zgloszenia/triage?sort=id')->status_is(200)
  ->element_exists('form#akcje[action="/dbn/zgloszenia/akcja"]')
  ->element_exists('input[name=wroc][value="/dbn/zgloszenia/triage?sort=id"]')
  ->element_exists('nav a[href="/dbn/statystyka"]')
  ->element_exists('nav a[href="/dbn/zgloszenia/wybrane?sort=id"]')
  ->element_exists('script[src="/dbn/dbn.js"]');
$csrf = $t->tx->res->dom->at('input[name=csrf_token]')->val;

# Adres powrotu z prefiksem przyjęty i bez podwójnego /dbn
$t->post_ok( '/dbn/zgloszenia/akcja' => form => { akcja => 'wybierz', id => 1, wroc => '/dbn/zgloszenia/triage?sort=id', csrf_token => $csrf } )
  ->status_is(302)->header_is( Location => '/dbn/zgloszenia/triage?sort=id' );
$t->post_ok( '/dbn/zgloszenia/akcja' => form => { akcja => 'zwroc', id => 1, wroc => 'https://zly.example/', csrf_token => $csrf } )
  ->status_is(302)->header_is( Location => '/dbn/zgloszenia/triage' );
$t->get_ok('/dbn/statystyka')->status_is(200)->element_exists('a[href^="/dbn/zgloszenia/triage?"]');

$t->get_ok('/dbn/dbn.css')->status_is(200);

# Log do pliku
$t->app->log->info('test logu');
like Mojo::File->new($log)->slurp, qr/Logowanie: Jan Kowalski \(bor 7\).*wybierz 1\/1 \[1\].*test logu/s, 'akcje zapisane w pliku logu';

done_testing;
