use v5.36;
use utf8;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Test::More;
use Test::Mojo;
use File::Temp qw( tempdir );
use DBI;
use Crypt::Eksblowfish::Bcrypt qw( bcrypt en_base64 );

binmode $_, ':encoding(UTF-8)' for Test::More->builder->output, Test::More->builder->failure_output;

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

my $xml1 = <<'XML';
<record xmlns="http://www.loc.gov/MARC21/slim">
  <leader>00000nam a2200000 i 4500</leader>
  <controlfield tag="001">b0000000000001</controlfield>
  <datafield tag="040" ind1=" " ind2=" "><subfield code="a">WA N</subfield><subfield code="c">WA N</subfield></datafield>
  <datafield tag="245" ind1="1" ind2="0"><subfield code="a">Tytuł[U+00A0]pierwszy</subfield></datafield>
  <datafield tag="650" ind1=" " ind2="7"><subfield code="a">Historia $x 20 w.</subfield></datafield>
</record>
XML
my $xml2 = <<'XML';
<record xmlns="http://www.loc.gov/MARC21/slim">
  <leader>00000nam a2200000 i 4500</leader>
  <controlfield tag="001">b0000000000002</controlfield>
  <datafield tag="245" ind1="1" ind2="0"><subfield code="a">Drugi[U+00A0]tytuł</subfield></datafield>
</record>
XML
my $ins = $dbn->prepare( 'INSERT INTO dbn (bnid,mms,haslo,tworca,enter,tag,code,info,xml,insdate,reqdate,donedate,skipdate,lockbor)
                          VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)' );
my @r1 = ( 'b0000000000001', '991', 'Tytuł pierwszy', 'WA N', '261201' );
my @r2 = ( 'b0000000000002', '992', 'Drugi tytuł',    'WA N', '261201' );
$ins->execute( @r1, '245', 'a', 'nietypowa spacja', $xml1, '2026-12-01', undef, undef, undef, undef );           # 1 triage
$ins->execute( @r1, '650', 'a', 'dolar w podpolu',  $xml1, '2026-12-01', undef, undef, undef, 7 );               # 2 wybrany (mój)
$ins->execute( @r1, '650', 'x', 'tag spoza MARC',   $xml1, '2026-12-01', undef, undef, undef, 8 );               # 3 innej osoby
$ins->execute( @r1, '100', 'a', 'cyfry w 100$a',    $xml1, '2026-12-01', undef, '2026-12-05', undef, undef );    # 4 zamknięty
$ins->execute( @r2, '245', 'a', 'nietypowa spacja', $xml2, '2026-12-01', undef, undef, undef, undef );           # 5 triage
$ins->execute( @r2, '245', 'b', 'nietypowa spacja', $xml2, '2026-12-01', undef, undef, '2026-12-02', 7 );        # 6 pomijany

my $t = Test::Mojo->new( DBNApp => { secrets => ['test'], db => \%db } );
$t->get_ok('/zgloszenia/mail?bnid=b0000000000001')->status_is(302)->header_like( Location => qr{/login$} );
$t->get_ok('/login');
my $csrf = $t->tx->res->dom->at('input[name=csrf_token]')->val;
$t->post_ok( '/login' => form => { login => 'jan', haslo => 'tajne', csrf_token => $csrf } )->status_is(302);

# Lista: link do maila ze wszystkimi błędami rekordu (otwarte, wolne albo moje)
$t->get_ok('/zgloszenia/triage?sort=id&limit=20')->status_is(200)
  ->element_exists('button[formaction="/zgloszenia/mail"]')
  ->element_count_is( 'a[href^="/zgloszenia/mail?bnid=b0000000000001"]', 1 )
  ->element_exists_not('a[href^="/zgloszenia/mail?bnid=b0000000000002"]')
  ->element_exists('details.mail a[href^="mailto:"][target=_blank]');

# Wszystkie błędy rekordu: jeden rekord, dwa błędy, bez wpisu innej osoby i zamkniętego
$t->get_ok('/zgloszenia/mail?bnid=b0000000000001&wroc=/zgloszenia/triage?sort=id')->status_is(200)
  ->text_like( 'h2' => qr/wszystkie błędy rekordu b0000000000001/ )
  ->element_count_is( 'input[name=id]', 2 )
  ->element_exists('input[name=id][value=1]')->element_exists('input[name=id][value=2]')
  ->element_exists('input[name=wroc][value="/zgloszenia/triage?sort=id"]')
  ->element_exists('button[name=akcja][value=zglos]')
  ->element_exists('section.mail a[href^="mailto:"][target=_blank]');
my $tresc = $t->tx->res->dom->at('pre.mail-tresc')->text;
my $temat = $t->tx->res->dom->at('section.mail p:nth-of-type(2) span')->text;
like $temat, qr/– b0000000000001$/, 'temat z numerem rekordu';
like $tresc, qr/^Dzień dobry,\n\nw rekordzie bibliograficznym b0000000000001 \(Tytuł pierwszy\) wykryto błędy \(2\)/, 'początek';
is scalar( () = $tresc =~ /Dzień dobry/g ), 1, 'jedno powitanie';
is scalar( () = $tresc =~ /Jan Kowalski/g ), 1, 'jeden podpis';
like $tresc, qr/\nW tym rekordzie w polu 245 zamiast zwykłej spacji/, 'treść błędu z szablonu, od wielkiej litery';
like $tresc, qr/<subfield code="a">Historia \$x 20 w\.<\/subfield>   <--\n<\/datafield>/, 'dolar w widoku XML';
like $tresc, qr/Jan Kowalski\n$/, 'podpis na końcu';
unlike $tresc, qr/tag spoza MARC|^1\. Rekord/m, 'bez wpisu innej osoby i bez numeracji przy jednym rekordzie';
like $tresc, qr/opisane niżej\.\n\nPole 040 rekordu:\n040    \$a WA N \$c WA N\n\nW tym rekordzie/, '040 raz, pod wstępem';
is scalar( () = $tresc =~ /^040 /mg ), 1, '040 tylko raz w mailu';
like $tresc, qr/\(twarda spacja\)\.\nTaki odstęp wygląda jak spacja/, 'niepowtarzające się objaśnienie przy błędzie, w pierwotnym układzie';
unlike $tresc, qr/^---|Dotyczy/m, 'bez separatora i bez „Dotyczy”';

# Zaznaczone: dwa rekordy w kolejności z listy; wpisy niedostępne pominięte
$t->post_ok( '/zgloszenia/mail' => form => { id => [ 5, 1, 3, 4, 6 ], wroc => '/zgloszenia/triage' } )->status_is(200)
  ->text_like( 'p.blad' => qr/Pominięto zaznaczone wpisy \(3\)/ )
  ->element_count_is( 'input[name=id]', 2 );
$tresc = $t->tx->res->dom->at('pre.mail-tresc')->text;
$temat = $t->tx->res->dom->at('section.mail p:nth-of-type(2) span')->text;
is $temat, 'nietypowa spacja w treści pola (rekordy: 2)', 'temat: wspólny typ błędu i liczba rekordów';
like $tresc, qr/w rekordach poniżej \(2\) wykryto błędy \(2\)/, 'wstęp';
like $tresc, qr/1\. Rekord bibliograficzny b0000000000002 \(Drugi tytuł\).*2\. Rekord bibliograficzny b0000000000001/s,
  'rekordy w kolejności zaznaczenia';
like $tresc, qr/2\. Rekord bibliograficzny b0000000000001 \(Tytuł pierwszy\)\n040    \$a WA N \$c WA N\n\n/, '040 pod nagłówkiem rekordu';
like $tresc, qr/1\. Rekord bibliograficzny b0000000000002 \(Drugi tytuł\)\n\n/, 'rekord bez 040: sam nagłówek';
like $tresc, qr/U\+00A0 \(twarda spacja\)/, 'nazwy znaków z szablonu';
is scalar( () = $tresc =~ /Taki odstęp wygląda jak spacja/g ), 1, 'powtarzające się objaśnienie raz';
like $tresc, qr/Znak: U\+00A0 \(twarda spacja\)\.\n\nTaki odstęp wygląda jak spacja, ale utrudnia wyszukiwanie\.\n\nProszę o zastąpienie go zwykłą spacją\.\n\nJan Kowalski\n$/,
  'wspólne objaśnienie na końcu, bez „Dotyczy”';
unlike $tresc, qr/^---|Dotyczy/m, 'bez separatora i nagłówka objaśnienia';

$t->post_ok( '/zgloszenia/mail' => form => { wroc => '/zgloszenia/wybrane' } )->status_is(302)
  ->header_is( Location => '/zgloszenia/wybrane' );
$t->get_ok('/zgloszenia/mail?id=3&id=4')->status_is(200)->content_like(qr/Brak otwartych wpisów/)
  ->element_exists_not('button[value=zglos]');
$t->get_ok('/zgloszenia/mail?bnid=x;DROP&wroc=http://zly.example/')->status_is(302)
  ->header_is( Location => '/zgloszenia/triage' );

# Oznacz jako zgłoszone: wolny wpis zostaje wybrany, wszystkie dostają reqdate
my $dzis = $t->app->build_controller->dzis;
$t->post_ok( '/zgloszenia/akcja' => form => { akcja => 'zglos', id => [ 1, 2, 3, 4, 6 ], wroc => '/zgloszenia/triage?sort=id' } )
  ->status_is(302);
$t->get_ok('/zgloszenia/triage?sort=id')->content_like(qr/Formularz wygasł/);
$csrf = $t->tx->res->dom->at('input[name=csrf_token]')->val;
$t->post_ok( '/zgloszenia/akcja' => form => { akcja => 'zglos', id => [ 1, 2, 3, 4, 6 ], wroc => '/zgloszenia/triage?sort=id', csrf_token => $csrf } )
  ->status_is(302);
$t->get_ok('/zgloszenia/triage?sort=id')->content_like(qr/Oznaczono jako zgłoszone: 2 z 5\./);
my %stan = map { $_->[0] => [ $_->[1], $_->[2] ] } @{ $dbn->selectall_arrayref('SELECT id, lockbor, reqdate FROM dbn') };
is_deeply $stan{1}, [ 7, $dzis ], 'wolny wpis wybrany i zgłoszony';
is_deeply $stan{2}, [ 7, $dzis ], 'mój wpis zgłoszony';
is_deeply $stan{3}, [ 8, undef ], 'wpis innej osoby bez zmian';
is_deeply $stan{4}, [ undef, undef ], 'zamknięty bez zmian';
is_deeply $stan{6}, [ 7, undef ], 'pomijany bez zmian';
$t->get_ok('/zgloszenia/zgloszone?sort=id&limit=20')->element_count_is( 'article.wpis', 2 );

# Mail z zakładki Zgłoszone (ponowne zgłoszenie) nadal możliwy
$t->get_ok('/zgloszenia/mail?bnid=b0000000000001')->status_is(200)->element_count_is( 'input[name=id]', 2 )
  ->content_like(qr/zgłoszony \Q$dzis\E/);

done_testing;
