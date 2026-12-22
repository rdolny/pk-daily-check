package DBNApp;
use Mojo::Base 'Mojolicious', -signatures;
use DBI;
use POSIX qw( strftime );
use DBNApp::Model::Zgloszenia;
use DBNApp::Model::Koha;
use DBNApp::Model::Statystyka;
use DBNApp::MARC;
use DBNApp::Maile;
use DBNApp::Weryfikacja;
use DBNApp::Powtorzone;

sub startup ($self) {
    my $config = $self->plugin(
        Config => { file => $ENV{DBN_APP_CONFIG} // $self->home->child('dbn_app.conf') } );

    # Log do pliku (np. app/log/production.log); bez tego na STDERR
    if ( my $log = $config->{log} ) {
        $self->log->path($log);
        $self->log->level( $config->{log_level} ) if $config->{log_level};
    }
    $self->secrets( $config->{secrets} // die "Brak secrets w konfiguracji\n" );
    $self->sessions->cookie_name('dbnapp');
    $self->sessions->default_expiration( 7 * 24 * 3600 );
    $self->sessions->secure(1) if $config->{secure_cookie};

    # Za Apache pod ścieżką, np. /dbn: adresy generowane z prefiksem, ciasteczko
    # tylko dla tej ścieżki. Prefiks w żądaniu jest zdejmowany, więc działa
    # ProxyPass /dbn/ http://127.0.0.1:8090/dbn/ (i też bez /dbn/ na końcu).
    if ( my $prefiks = $config->{prefiks} ) {
        my @czesci = grep {length} split m{/}, $prefiks;
        $prefiks = join( '/', '', @czesci ) . '/';
        $self->sessions->cookie_path( join '/', '', @czesci );
        $self->hook( before_dispatch => sub ($c) {
            my $url  = $c->req->url;
            my $sciezka = $url->path;
            my $p    = $sciezka->parts;
            if ( @$p >= @czesci && join( '/', @$p[ 0 .. $#czesci ] ) eq join( '/', @czesci ) ) {
                splice @$p, 0, scalar @czesci;
                $sciezka->leading_slash(1);
                $sciezka->trailing_slash(0) unless @$p;
            }
            $url->base->path($prefiks);
        } );
    }

    my $db = $config->{db} // _bazy_z_cfg( $config->{tt_cfg} // '/home/rd/tt/tt.cfg' );

    # Połączenie tworzone w każdym procesie osobno (prefork)
    for my $nazwa (qw( dbn koha )) {
        my $c = $db->{$nazwa} or die "Brak bazy $nazwa w konfiguracji\n";
        $self->helper( "db_$nazwa" => sub ($ctl) {
            DBI->connect_cached( $c->{dsn}, $c->{user}, $c->{pass}, _atrybuty( $c->{dsn} ) );
        } );
    }
    $self->helper( zgloszenia => sub ($c) { DBNApp::Model::Zgloszenia->new( dbh => $c->db_dbn ) } );
    $self->helper( koha       => sub ($c) { DBNApp::Model::Koha->new( dbh => $c->db_koha ) } );
    $self->helper( statystyka => sub ($c) { DBNApp::Model::Statystyka->new( dbh => $c->db_dbn ) } );
    $self->helper( dzis       => sub ($c) { strftime( '%Y-%m-%d', localtime ) } );
    $self->helper( marc_tekst => sub ( $c, $xml ) { DBNApp::MARC::xml_na_tekst($xml) } );
    $self->helper( operator   => sub ($c) { $c->session('bor') } );
    # Liczba z odstępami tysięcy (twarda spacja), np. 28 941
    $self->helper( liczba => sub ( $c, $n ) {
        my $s = int( $n // 0 );
        1 while $s =~ s/^(-?\d+)(\d{3})/$1\x{a0}$2/;
        return $s;
    } );

    # Adres listy z filtrami z sesji (sortowanie, liczba na stronie itp.),
    # w których filtry wpisów zastępuje podanymi, np. typ => 'b', info => '...'
    $self->helper( url_lista => sub ( $c, $stan, %filtry ) {
        my $p = Mojo::Parameters->new( $c->session('filtry') // '' );
        $p->remove($_) for grep { /^(typ|info|bez|dodane_od|dodane_do|f_\w+)$/ } @{ $p->names };
        $p->append( map { ( $_ => $filtry{$_} ) } sort keys %filtry );
        return $c->url_for( 'lista', stan => $stan )->query($p);
    } );

    # Adres zakładki z filtrami zapisanymi w sesji
    $self->helper( url_zakladki => sub ( $c, $stan ) {
        my $url = $c->url_for( 'lista', stan => $stan );
        $url->query( Mojo::Parameters->new( $c->session('filtry') ) ) if $c->session('filtry');
        return $url;
    } );

    my $powtorzone = DBNApp::Powtorzone->new(
        katalog => $config->{kontrola} // $self->home->child( '..', 'kontrola' )->to_string );
    $self->helper( powtorzone => sub ($c) {$powtorzone} );

    my $maile = DBNApp::Maile->new(
        powtorzone => $powtorzone,
        katalog => $config->{maile} // $self->home->child('maile')->to_string,
        $config->{mail_do} ? ( adres => $config->{mail_do} ) : (),
    );
    $self->helper( maile => sub ($c) {$maile} );

    my $weryfikacja = DBNApp::Weryfikacja->new(
        skrypt => $config->{skrypt} // $self->home->child( '..', 'pk-daily-check.pl' )->to_string );
    $self->helper( weryfikacja => sub ($c) {$weryfikacja} );
    $self->ua->connect_timeout(10)->request_timeout(30)->max_redirects(3);

    my $r = $self->routes;
    $r->get('/login')->to('auth#formularz')->name('login');
    $r->post('/login')->to('auth#zaloguj');
    $r->post('/logout')->to('auth#wyloguj')->name('logout');

    my $zalogowany = $r->under( '/' => sub ($c) {
        return 1 if $c->session('bor');
        $c->redirect_to('login');
        return undef;
    } );
    $zalogowany->get('/')->to( cb => sub ($c) { $c->redirect_to( 'lista', stan => 'triage' ) } );
    $zalogowany->get('/statystyka')->to('statystyka#pokaz')->name('statystyka');
    $zalogowany->any( [qw( GET POST )] => '/zgloszenia/mail' )->to('zgloszenia#mail')->name('mail_zbiorczy');
    $zalogowany->get('/zgloszenia/:stan')->to('zgloszenia#lista')->name('lista');
    $zalogowany->post('/zgloszenia/akcja')->to('zgloszenia#akcja')->name('akcja');
    $zalogowany->get('/zgloszenia/weryfikuj/<id:num>')->to('zgloszenia#weryfikuj')->name('weryfikuj');
    $zalogowany->post('/zgloszenia/zamknij/<id:num>')->to('zgloszenia#zamknij')->name('zamknij');
}

sub _atrybuty ($dsn) {
    my %a = ( RaiseError => 1, PrintError => 0, AutoCommit => 1 );
    $a{mysql_enable_utf8mb4} = 1 if $dsn =~ /^dbi:mysql:/i;
    $a{sqlite_unicode}       = 1 if $dsn =~ /^dbi:SQLite:/i;
    return \%a;
}

# Plik z trzema kolumnami rozdzielonymi tabulatorami: sekcja, klucz, wartość
sub _bazy_z_cfg ($plik) {
    my %cfg;
    open my $f, '<:encoding(UTF-8)', $plik or die "$plik: $!\n";
    while ( my $l = <$f> ) {
        chomp $l;
        my ( $s, $k, $v ) = split /\t/, $l;
        $cfg{$s}{$k} = $v if defined $v;
    }
    return {
        map {
            my $c = $cfg{$_} or die "Brak sekcji $_ w $plik\n";
            ( $_ => { dsn => "dbi:mysql:$c->{name}", user => $c->{user}, pass => $c->{pass} } )
        } qw( dbn koha )
    };
}

1;
