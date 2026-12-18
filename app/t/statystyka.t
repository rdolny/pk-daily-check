use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Test::Mojo;
use File::Temp qw( tempdir );
use DBI;
use Crypt::Eksblowfish::Bcrypt qw( bcrypt en_base64 );
use DBNApp::Model::Statystyka;

binmode $_, ':encoding(UTF-8)' for Test::More->builder->output, Test::More->builder->failure_output;

my $dir = tempdir( CLEANUP => 1 );
my %db  = map { $_ => { dsn => "dbi:SQLite:dbname=$dir/$_.db" } } qw( dbn koha );
my $dbn  = DBI->connect( $db{dbn}{dsn},  '', '', { RaiseError => 1, sqlite_unicode => 1 } );
my $koha = DBI->connect( $db{koha}{dsn}, '', '', { RaiseError => 1, sqlite_unicode => 1 } );
$koha->do('CREATE TABLE borrowers (borrowernumber INT, userid TEXT, password TEXT, firstname TEXT, surname TEXT)');
$koha->do( 'INSERT INTO borrowers VALUES (?,?,?,?,?)', undef, 9, 'jan2', '', 'Jan', 'Kowalski' );
$koha->do( 'INSERT INTO borrowers VALUES (?,?,?,?,?)', undef, 7, 'jan',
    bcrypt( 'tajne', '$2a$08$' . en_base64( join '', map { chr int rand 256 } 1 .. 16 ) ), 'Jan', 'Kowalski' );
$dbn->do( '
    CREATE TABLE dbn (
        id INTEGER PRIMARY KEY AUTOINCREMENT, bnid TEXT, mms TEXT, haslo TEXT, tworca TEXT,
        enter TEXT, tag TEXT, code TEXT, info TEXT, xml TEXT, insdate TEXT,
        reqdate TEXT, donedate TEXT, skipdate TEXT, lockbor INT
    )' );
my $ins = $dbn->prepare( 'INSERT INTO dbn (bnid,tworca,tag,code,info,insdate,reqdate,donedate,skipdate,lockbor)
                          VALUES (?,?,?,?,?,?,?,?,?,?)' );
#              bnid              twórca  tag    kod  info                  dodany        zgłoszony     zrobiony      pomijany      lockbor
$ins->execute( 'b1000000000001', 'WA N', '245', 'a', 'nietypowa spacja',  '2026-12-01', undef,        undef,        undef,        undef );    # triage
$ins->execute( 'b1000000000001', 'WA N', '245', 'a', 'dolar w podpolu',   '2026-12-01', undef,        undef,        undef,        undef );    # triage, to samo pole
$ins->execute( 'b1000000000002', 'KR U', '551', '_', 'tag spoza MARC',    '2026-12-01', undef,        undef,        undef,        7 );        # wybrane
$ins->execute( 'b1000000000003', 'KR U', '551', '_', 'tag spoza MARC',    '2026-12-01', '2026-12-02', undef,        undef,        7 );        # zgłoszone
$ins->execute( 'b1000000000004', 'KR U', '551', '_', 'tag spoza MARC',    '2026-12-01', '2026-12-02', '2026-12-04', undef,        7 );        # zrobione
$ins->execute( 'b1000000000005', 'WA N', '551', '_', 'tag spoza MARC',    '2026-12-02', undef,        '2026-12-03', undef,        undef );    # zamknięte bez wyboru
$ins->execute( 'b1000000000006', 'WA N', '551', '_', 'tag spoza MARC',    '2026-12-02', undef,        undef,        '2026-12-03', 7 );        # pomijane
$ins->execute( 'b1000000000008', 'WA N', '551', '_', 'tag spoza MARC',    '2026-12-03', undef,        undef,        undef,        9 );        # wybrane, drugie konto
$ins->execute( 'a1000000000007', 'WA N', '100', 'a', 'cyfry w 100$a',     '2026-12-03', undef,        undef,        undef,        undef );    # triage AUT

my $s = DBNApp::Model::Statystyka->new( dbh => $dbn );

my $st = $s->stan_wg_bledu('');
is_deeply $st->{b}{'tag spoza MARC'}, { wybrane => 2, zgloszone => 1, zrobione => 1, zamkniete => 1, pomijane => 1 }, 'stany BIB';
is_deeply $st->{a}{'cyfry w 100$a'}, { triage => 1 }, 'stany AUT';
ok !exists $s->stan_wg_bledu('a')->{b}, 'filtr typu';

is_deeply $s->tworcy(''), [ { tworca => 'WA N', a => 1, b => 2, razem => 3 } ], 'twórcy: tylko Triage';

my $p = $s->przeplyw( '', '2026-12-01', '2026-12-05' );
is scalar @$p, 5, 'dni okresu, także bez zmian';
is_deeply [ map { $_->{otwarte} } @$p ], [ 5, 7, 7, 6, 6 ], 'otwarte na koniec dnia (ostatni = otwarte z podsumowania)';
is_deeply $p->[2], { dzien => '2026-12-03', dodane => 2, zrobione => 0, zamkniete => 1, pominiete => 1, otwarte => 7 }, 'dzień ze zmianami';
is $s->przeplyw( '', '2026-12-03', '2026-12-03' )->[0]{otwarte}, 7, 'otwarte liczone od początku danych';
is $s->pierwszy_dzien, '2026-12-01', 'pierwszy dzień';

my $pod = $s->podsumowanie( '', '2026-12-01', '2026-12-31' );
is $pod->{otwarte},   6, 'otwarte';
is $pod->{triage},    3, 'w triage';
is $pod->{zamkniete}, 2, 'zamknięte w okresie';
is $pod->{sredni_czas}, 2, 'średni czas zamknięcia: (3 + 1) / 2';
is $s->podsumowanie( '', '2026-12-04', '2026-12-31' )->{zamkniete}, 1, 'zamknięte w krótszym okresie';

my $op = $s->operatorzy( '', '2026-12-01', '2026-12-31' );
is_deeply $op, [ { lockbor => 7, wybrane => 1, zgloszone => 1, zrobione => 1, pomijane => 1, zrobione_w_okresie => 1 },
                 { lockbor => 9, wybrane => 1, zrobione_w_okresie => 0 } ], 'operatorzy';

is_deeply $s->duplikaty(''), [ { bnid => 'b1000000000001', tag => '245', code => 'a', bledy => [ 'dolar w podpolu', 'nietypowa spacja' ] } ],
  'kilka błędów w tym samym polu';

# Filtry: twórca (LIKE) i błąd
is_deeply $s->stan_wg_bledu( { tworca => 'KR U' } ), { b => { 'tag spoza MARC' => { wybrane => 1, zgloszone => 1, zrobione => 1 } } },
  'stany jednego twórcy';
is_deeply [ sort keys %{ $s->stan_wg_bledu( { tworca => 'WA%', typ => 'b' } )->{b} } ], [ 'dolar w podpolu', 'nietypowa spacja', 'tag spoza MARC' ],
  'twórca z %';
is $s->podsumowanie( { tworca => 'WA N', info => 'nietypowa spacja' }, '2026-12-01', '2026-12-31' )->{otwarte}, 1, 'twórca i błąd';
is_deeply $s->tworcy( { info => 'cyfry w 100$a' } ), [ { tworca => 'WA N', a => 1, b => 0, razem => 1 } ], 'twórcy z jednym błędem';
is $s->przeplyw( { tworca => 'KR U' }, '2026-12-05', '2026-12-05' )->[0]{otwarte}, 2, 'przepływ jednego twórcy';
is scalar @{ $s->duplikaty( { tworca => 'KR U' } ) }, 0, 'duplikaty jednego twórcy';
is_deeply [ map { $_->{lockbor} } @{ $s->operatorzy( { tworca => 'KR U' }, '2026-12-01', '2026-12-31' ) } ], [7], 'operatorzy jednego twórcy';

# Wpisy dodane w okresie
my $dzien = { dodane_od => '2026-12-02', dodane_do => '2026-12-02' };
is_deeply $s->stan_wg_bledu($dzien), { b => { 'tag spoza MARC' => { zamkniete => 1, pomijane => 1 } } }, 'stany wpisów dodanych jednego dnia';
is_deeply $s->tworcy( { dodane_od => '2026-12-03', dodane_do => '2026-12-03' } ), [ { tworca => 'WA N', a => 1, b => 0, razem => 1 } ],
  'twórcy: tylko dodane w okresie';
is scalar @{ $s->duplikaty($dzien) }, 0, 'duplikaty dodanych w okresie';
my $pd = $s->podsumowanie( { dodane_od => '2026-12-01', dodane_do => '2026-12-01' }, '2026-12-01', '2026-12-31' );
is_deeply [ @$pd{qw( dodane otwarte triage zamkniete )} ], [ 5, 4, 2, 2 ], 'podsumowanie: dodane, otwarte, triage z okresu; zamknięte – wszystkie';
is $s->podsumowanie( '', '2026-12-01', '2026-12-31' )->{dodane}, 9, 'dodane bez okresu: wszystkie';

# Strona
my $t = Test::Mojo->new( DBNApp => { secrets => ['test'], db => \%db } );
$t->get_ok('/statystyka')->status_is(302);

# Strona logowania: statystyka bez logowania, bez linków do listy
$t->get_ok('/login')->status_is(200)
  ->text_is( 'section.statystyka-ogolna h2' => 'Stan wpisów wg typu błędu – AUT' )
  ->element_exists('section.statystyka-ogolna h2:nth-of-type(1)')
  ->content_like(qr/Stan wpisów wg typu błędu – BIB/)
  ->content_like(qr/Wpisy wg twórcy/)
  ->element_exists_not('section.statystyka-ogolna a');
my @tw = $t->tx->res->dom->find('section.statystyka-ogolna section:last-of-type tbody tr')->map( sub { [ map { $_->all_text =~ s/^\s+|\s+$//gr } $_->find('td')->each ] } )->each;
is_deeply $tw[0], [ 'WA N', 3, 1, '', 1, '', 1, 6 ], 'WA N: triage 3, wybrane 1 (inne konto), pomijane 1, zamknięte 1'
  or diag explain \@tw;
is_deeply $tw[1], [ 'KR U', '', 1, 1, '', 1, '', 3 ], 'KR U: wybrane, zgłoszone, zrobione';
$t->post_ok( '/login' => form => { login => 'jan', haslo => 'zle', csrf_token => $t->tx->res->dom->at('input[name=csrf_token]')->val } )
  ->status_is(401)->content_like(qr/Wpisy wg twórcy/);
$t->get_ok('/login');
$t->post_ok( '/login' => form =>
      { login => 'jan', haslo => 'tajne', csrf_token => $t->tx->res->dom->at('input[name=csrf_token]')->val } );

$t->get_ok('/zgloszenia/triage?sort=insdate&limit=5');    # filtry w sesji
$t->get_ok('/statystyka')->status_is(200)
  ->element_exists('nav a.wybrana[href="/statystyka"]')
  ->text_is( '.kafel:nth-child(1) .kafel-liczba' => '6' )
  ->text_is( '.kafel:nth-child(2) .kafel-liczba' => '3' )
  ->element_exists('script#dane-przeplywu')
  ->element_exists('a[href="/zgloszenia/triage?sort=insdate&limit=5&info=cyfry+w+100%24a&typ=a"]')
  ->element_exists('a[href="/zgloszenia/triage?sort=insdate&limit=5&f_tworca=WA+N&typ=b"]')
  ->content_like(qr/Jan Kowalski \(nr 7\)/)->content_like(qr/Jan Kowalski \(nr 9\)/)
  ->content_like(qr/b1000000000001/);
my $dane = Mojo::JSON::from_json( $t->tx->res->dom->at('script#dane-przeplywu')->text );
is $dane->[0]{dzien}, '2026-12-01', 'wykres od pierwszego dnia danych';

$t->get_ok('/statystyka?typ=a&od=2026-12-03&do=2026-12-01')->status_is(200)
  ->text_is( '.kafel:nth-child(1) .kafel-liczba' => '1' )
  ->element_exists_not('a[href*="typ=b"]');
$dane = Mojo::JSON::from_json( $t->tx->res->dom->at('script#dane-przeplywu')->text );
is_deeply [ map { $_->{dzien} } @$dane ], [qw( 2026-12-01 2026-12-02 2026-12-03 )], 'odwrócony okres poprawiony';
$t->get_ok('/statystyka?od=zle&do=2026-13-45&typ=x')->status_is(200);


$t->get_ok('/statystyka?tworca=KR+U')->status_is(200)
  ->text_is( '.kafel:nth-child(1) .kafel-liczba' => '2' )
  ->text_like( '.aktywne-filtry' => qr/twórca KR U/ )
  ->element_exists('input[name=tworca][value="KR U"]')
  ->element_exists('datalist#lista-tworcow option[value="WA N"]')
  ->element_exists_not('a[href*="f_bnid"]');
$t->get_ok('/statystyka?tworca=WA+N&info=nietypowa+spacja')->status_is(200)
  ->text_is( '.kafel:nth-child(1) .kafel-liczba' => '1' )
  ->element_exists('select[name=info] option[value="nietypowa spacja"][selected]')
  ->element_exists('a[href="/zgloszenia/triage?sort=insdate&limit=5&f_tworca=WA+N&info=nietypowa+spacja&typ=b"]');
$t->get_ok('/statystyka')
  ->element_exists('a[href^="/statystyka?typ=&tworca=WA+N"]')
  ->element_exists_not('.aktywne-filtry');

# Okres jednego dnia: zestawienia tylko z wpisów dodanych tego dnia, linki do listy z datami
$t->get_ok('/statystyka?od=2026-12-02&do=2026-12-02')->status_is(200)
  ->text_like( '.aktywne-filtry' => qr/dodane 2026-12-02/ )
  ->text_is( '.kafel:nth-child(1) .kafel-liczba' => '2' )
  ->text_like( '.kafel:nth-child(2)' => qr/z nich nadal otwarte/ )
  ->text_is( '.kafel:nth-child(2) .kafel-liczba' => '0' )
  ->content_unlike(qr/nietypowa spacja<\/td>/)
  ->element_exists_not('a[href*="f_tworca=WA+N&typ=b"]');
$t->get_ok('/statystyka?od=2026-12-03&do=2026-12-03')->status_is(200)
  ->element_exists('a[href="/zgloszenia/triage?sort=insdate&limit=5&dodane_do=2026-12-03&dodane_od=2026-12-03&f_tworca=WA+N&typ=a"]');
$t->get_ok('/zgloszenia/triage?dodane_od=2026-12-03&dodane_do=2026-12-03')->status_is(200)
  ->element_count_is( 'article.wpis', 1 )->content_like(qr/a1000000000007/)
  ->element_exists('input[name=dodane_od][value=2026-12-03]');
$t->get_ok('/zgloszenia/triage?dodane_od=x%27&dodane_do=&limit=20')->status_is(200)->element_count_is( 'article.wpis', 3 );
$t->get_ok('/statystyka')->element_exists_not('.aktywne-filtry')->text_like( '.kafel:nth-child(1)' => qr/otwarte wpisy/ );

done_testing;
