package DBNApp::Controller::Zgloszenia;
use Mojo::Base 'Mojolicious::Controller', -signatures;
use DBNApp::Model::Zgloszenia;

my @LIMITY = ( 1, 5, 10, 20, 50, 100 );

# Przyciski dostępne w danej zakładce: [ akcja, etykieta, etykieta u góry
# listy (domyślnie: etykieta + „zaznaczone”) ]
my %AKCJE_STANU = (
    triage    => [ [ wybierz => 'Wybierz' ], [ zglos => 'Oznacz jako zgłoszony', 'Oznacz zaznaczone jako zgłoszone' ], [ usun => 'Usuń' ] ],
    wybrane   => [ [ zgloszone => 'Zgłoszone' ], [ pomijaj => 'Pomijaj' ], [ zrobione => 'Zrobione' ], [ zwroc => 'Zwróć' ], [ usun => 'Usuń' ] ],
    zgloszone => [ [ zrobione => 'Zrobione' ], [ pomijaj => 'Pomijaj' ], [ wyczysc => 'Cofnij do wybranych' ], [ zwroc => 'Zwróć' ] ],
    pomijane  => [ [ wyczysc => 'Cofnij do wybranych' ], [ zwroc => 'Zwróć' ] ],
    zrobione  => [ [ wyczysc => 'Cofnij do wybranych' ] ],
);

# Parametry widoku zapamiętywane w sesji (bez offset, który zależy od zakładki)
sub filtr ($nazwa) { $nazwa =~ /^(typ|info|bez|dodane_od|dodane_do|sort|kier|limit|marc|mail|f_\w+)$/ }

sub lista ($c) {
    my $stan = $c->stash('stan');
    return $c->reply->not_found unless $DBNApp::Model::Zgloszenia::STAN{$stan};

    # Filtry z adresu zapisujemy w sesji; adres bez filtrów dostaje zapisane
    my $query = $c->req->url->query;
    if ( $c->param('wyczysc') ) {
        delete $c->session->{filtry};
        return $c->redirect_to( 'lista', stan => $stan );
    }
    if ( grep { filtr($_) } @{ $query->names } ) {
        my @pary = @{ $query->pairs };
        my $zapis = Mojo::Parameters->new;
        while ( my ( $k, $v ) = splice @pary, 0, 2 ) {
            $zapis->append( $k => $v ) if filtr($k);
        }
        $c->session( filtry => $zapis->to_string );
    }
    elsif ( my $zapis = $c->session('filtry') ) {
        my $url = $c->url_for( 'lista', stan => $stan )->query( Mojo::Parameters->new($zapis) );
        $url->query->merge( offset => $c->param('offset') ) if $c->param('offset');
        return $c->redirect_to($url);
    }

    my $limit = $c->param('limit') // 1;
    $limit = 1 unless grep { $_ eq $limit } @LIMITY;
    my $offset = $c->param('offset') // 0;
    $offset = 0 unless $offset =~ /^\d+$/;

    my %filtry = map { $_ => scalar $c->param("f_$_") } @DBNApp::Model::Zgloszenia::KOLUMNY;
    my $model  = $c->zgloszenia;
    my ( $wiersze, $ile ) = $model->lista(
        stan     => $stan,
        operator => $c->operator,
        typ      => scalar $c->param('typ'),
        filtry   => \%filtry,
        info     => $c->every_param('info'),
        dodane_od => scalar $c->param('dodane_od'),
        dodane_do => scalar $c->param('dodane_do'),
        bez      => $c->every_param('bez'),
        sort     => scalar $c->param('sort'),
        kier     => scalar $c->param('kier'),
        limit    => $limit,
        offset   => $offset,
    );
    for my $w (@$wiersze) {
        $w->{txt}  = $c->marc_tekst( $w->{xml} );
        $w->{grupy} = $w->{info} eq 'powtórzony ORCID' ? [ $c->powtorzone->grupy( $w->{bnid} ) ] : [];
        $w->{mail} = $c->maile->przygotuj( $w, $w->{txt}, $c->session('nazwa') );
    }
    my %bnid = map { $_->{bnid} => 1 } @$wiersze;
    my $bledy_rekordow = $model->bledy_rekordow( $c->operator, sort keys %bnid );

    $c->render(
        template => 'zgloszenia/lista',
        stany    => $model->stany,
        akcje    => $AKCJE_STANU{$stan},
        liczniki => $model->liczniki( $c->operator ),
        typy     => $model->typy_bledow,
        kolumny  => \@DBNApp::Model::Zgloszenia::KOLUMNY,
        limity   => \@LIMITY,
        wiersze  => $wiersze,
        bledy_rekordow => $bledy_rekordow,
        ile      => $ile,
        limit    => $limit,
        offset   => $offset,
    );
}

my %KOMUNIKAT = (
    wybierz   => 'Wybrano',
    zwroc     => 'Zwrócono do triage',
    zgloszone => 'Oznaczono jako zgłoszone',
    zglos     => 'Oznaczono jako zgłoszone',
    pomijaj   => 'Oznaczono jako pomijane',
    zrobione  => 'Oznaczono jako zrobione',
    wyczysc   => 'Wyczyszczono stan',
    usun      => 'Usunięto',
);

# Aktualny rekord z isoalma: odpowiedzi trzymane w pamięci procesu przez 10 minut
my %POBRANE;
my $WAZNOSC = 600;

# Wpis (BIB albo AUT) z identyfikatora w adresie albo undef
sub _wpis ($c) {
    my $w = $c->zgloszenia->wpis( $c->stash('id') );
    return $w && ( $w->{bnid} // '' ) =~ /^[ab][01]/ && ( $w->{mms} // '' ) =~ /^\d+$/ ? $w : undef;
}

# Promise z { tekst, czas } albo { blad, czas }
sub _pobierz_p ( $c, $w ) {
    my $teraz = time;
    delete @POBRANE{ grep { $POBRANE{$_}{czas} < $teraz - $WAZNOSC } keys %POBRANE };
    return Mojo::Promise->resolve( $POBRANE{ $w->{mms} } ) if $POBRANE{ $w->{mms} };

    return $c->ua->get_p( ( $c->config->{isoalma_url} // 'https://isoalma.bn.org.pl/cgi-bin/marc?mmsid=' ) . $w->{mms} )
      ->then( sub ($tx) {
        my $res = $tx->result;
        die 'isoalma: HTTP ' . $res->code . "\n" unless $res->is_success;
        return $POBRANE{ $w->{mms} } = { tekst => $res->text, czas => time };
      } )->catch( sub ($err) {
        $c->app->log->warn("Weryfikacja $w->{mms}: $err");
        return { blad => "Nie udało się pobrać rekordu: $err", czas => time };
      } );
}

# Promise z wynikiem weryfikacji wpisu
sub _wynik_p ( $c, $w, $p ) {
    my $wynik = $p->{blad} ? { stan => 'blad', komunikat => $p->{blad} } : $c->weryfikacja->sprawdz( $w, $p->{tekst} );
    return Mojo::Promise->resolve($wynik) if $wynik->{stan} ne 'grupa';
    return $c->_grupa_p( $w, $wynik );
}

# Powtórzony ORCID: błąd trwa, dopóki numer z tego rekordu ma jeszcze choć jeden
# inny rekord z grupy. Rekordy są pobierane po kolei, do pierwszego trafienia.
sub _grupa_p ( $c, $w, $wynik ) {
    my $dzien = $c->powtorzone->dzien
      or return Mojo::Promise->resolve(
        { %$wynik, stan => 'niesprawdzalny', komunikat => 'Brak listy powtórzonych identyfikatorów z pk-daily-check.pl.' } );
    my @do_sprawdzenia = map {
        my $g = $c->powtorzone->grupa( $_, $w->{bnid} );
        $g ? map { [ $g->{numer}, $_ ] } @{ $g->{inne} } : ();
    } @{ $wynik->{numery} };
    return Mojo::Promise->resolve(
        { %$wynik, stan => 'naprawiony', komunikat => "ORCID w aktualnym rekordzie nie powtarza się w innych rekordach (przebieg $dzien)." } )
      unless @do_sprawdzenia;

    my @bledy;
    my $nastepny;
    $nastepny = sub {
        my $x = shift @do_sprawdzenia;
        if ( !$x ) {
            undef $nastepny;
            return @bledy
              ? { %$wynik, stan => 'blad', komunikat => 'Nie udało się sprawdzić pozostałych rekordów z tym ORCID: ' . join '; ', @bledy }
              : { %$wynik, stan => 'naprawiony', komunikat => 'Tego ORCID nie ma już w pozostałych rekordach.' };
        }
        my ( $numer, $inny ) = @$x;
        return $c->_pobierz_p($inny)->then( sub ($p) {
            my @n = $p->{blad} ? () : eval { $c->weryfikacja->orcidy( $inny->{bnid}, $p->{tekst} ) };
            my $blad = $p->{blad} || $@;
            if ($blad) {
                push @bledy, "$inny->{bnid}: $blad";
            }
            elsif ( grep { $_ eq $numer } @n ) {
                undef $nastepny;
                return { %$wynik, stan => 'jest', komunikat => "Błąd nadal występuje: $numer ma też rekord $inny->{bnid} ($inny->{haslo})." };
            }
            return $nastepny->();
        } );
    };
    return Mojo::Promise->resolve->then($nastepny);
}

# Wpis można zamknąć jako naprawiony, gdy błędu nie ma w aktualnym rekordzie
my %DO_ZAMKNIECIA = ( naprawiony => 1, brak_rekordu => 1 );

sub weryfikuj ($c) {
    my $w = _wpis($c) or return $c->reply->not_found;
    $c->render_later;
    my $czas;
    $c->_pobierz_p($w)->then( sub ($p) {
        $czas = $p->{czas};
        return $c->_wynik_p( $w, $p );
    } )->then( sub ($wynik) {
        $c->render(
            template => 'zgloszenia/weryfikacja',
            w        => $w,
            wynik    => $wynik,
            czas     => $czas,
            zamknij  => $DO_ZAMKNIECIA{ $wynik->{stan} } && !$w->{donedate},
        );
    } )->catch( sub ($err) { $c->reply->exception($err) } );
}

# Zamknięcie wpisu, którego błąd został już poprawiony. Serwer sprawdza
# rekord jeszcze raz i zamyka wpis tylko wtedy, gdy błędu nie ma.
sub zamknij ($c) {
    my $w = _wpis($c) or return $c->reply->not_found;
    return $c->render( text => 'Formularz wygasł, odśwież stronę.', status => 403 )
      if $c->validation->csrf_protect->has_error('csrf_token');

    $c->render_later;
    my $czas;
    $c->_pobierz_p($w)->then( sub ($p) {
        $czas = $p->{czas};
        return $c->_wynik_p( $w, $p );
    } )->then( sub ($wynik) {
        my ( $komunikat, $zamkniety );
        if ( $w->{donedate} ) {
            $komunikat = "Wpis był już zamknięty ($w->{donedate}).";
        }
        elsif ( !$DO_ZAMKNIECIA{ $wynik->{stan} } ) {
            $komunikat = 'Nie zamknięto: ' . $wynik->{komunikat};
        }
        elsif ( $c->zgloszenia->ustaw( 'zamknij', $c->operator, $c->dzis, $w->{id} ) ) {
            $zamkniety = 1;
            $komunikat = 'Zamknięto jako naprawiony.';
            $c->app->log->info( sprintf '%s (bor %s): zamknij naprawiony %d (%s %s %s$%s)',
                $c->session('nazwa') // '', $c->operator, @$w{qw( id bnid info tag code )} );
        }
        else {
            $komunikat = 'Nie zamknięto: wpis jest wybrany przez inną osobę.';
        }
        $c->render(
            template  => 'zgloszenia/weryfikacja',
            w         => $w,
            wynik     => $wynik,
            czas      => $czas,
            zamknij   => 0,
            komunikat => $komunikat,
            zamkniety => $zamkniety,
        );
    } )->catch( sub ($err) { $c->reply->exception($err) } );
}

sub _wroc ($c) {
    # Tylko adres listy w tej aplikacji (z prefiksem, gdy działa pod ścieżką)
    my $wroc = $c->param('wroc') // '';
    my $baza = $c->req->url->base->path->to_string =~ s{/$}{}r;
    return $wroc =~ m{^\Q$baza\E/zgloszenia/[a-z]+(\?.*)?$} ? $wroc : $c->url_for( 'lista', stan => 'triage' )->to_string;
}

my $MAX_W_MAILU = 200;

# Mail zbiorczy: zaznaczone wpisy (id, z formularza listy) albo wszystkie
# otwarte błędy rekordu (bnid). Pomija wpisy innych osób, pomijane i zamknięte.
sub mail ($c) {
    my $wroc = $c->_wroc;
    my $bnid = $c->param('bnid');
    my @ids  = grep {/^\d+$/} @{ $c->every_param('id') };
    my $wpisy;
    if ( defined $bnid && $bnid =~ /^[ab]\d+$/ ) {
        $wpisy = $c->zgloszenia->do_maila( $c->operator, bnid => $bnid );
    }
    elsif (@ids) {
        $wpisy = $c->zgloszenia->do_maila( $c->operator, ids => \@ids );
    }
    else {
        $c->flash( blad => 'Nie zaznaczono żadnego wpisu.' );
        return $c->redirect_to( Mojo::URL->new($wroc) );
    }
    my $pominiete = @ids ? @ids - @$wpisy : 0;
    my $za_duzo   = @$wpisy > $MAX_W_MAILU ? @$wpisy - $MAX_W_MAILU : 0;
    splice @$wpisy, $MAX_W_MAILU if $za_duzo;

    my $mail = @$wpisy
      ? $c->maile->zbiorczy( [ map { [ $_, $c->marc_tekst( $_->{xml} ) ] } @$wpisy ], $c->session('nazwa') )
      : undef;
    $c->render(
        template  => 'zgloszenia/mail',
        stany     => $c->zgloszenia->stany,
        liczniki  => $c->zgloszenia->liczniki( $c->operator ),
        wpisy     => $wpisy,
        mail      => $mail,
        wroc      => $wroc,
        bnid      => $bnid,
        pominiete => $pominiete,
        za_duzo   => $za_duzo,
        max       => $MAX_W_MAILU,
    );
}

sub akcja ($c) {
    my $wroc = $c->_wroc;

    if ( $c->validation->csrf_protect->has_error('csrf_token') ) {
        $c->flash( blad => 'Formularz wygasł, spróbuj ponownie.' );
        return $c->redirect_to( Mojo::URL->new($wroc) );
    }
    # Przycisk przy wierszu: wiersz=ID:akcja; przyciski u góry: akcja + zaznaczone id
    my ( $akcja, @ids );
    if ( ( $c->param('wiersz') // '' ) =~ /^(\d+):(\w+)$/ ) {
        ( $akcja, @ids ) = ( $2, $1 );
    }
    else {
        $akcja = $c->param('akcja') // '';
        @ids   = @{ $c->every_param('id') };
    }
    unless ( $KOMUNIKAT{$akcja} ) {
        $c->flash( blad => 'Nieznana akcja.' );
        return $c->redirect_to( Mojo::URL->new($wroc) );
    }
    unless (@ids) {
        $c->flash( blad => 'Nie zaznaczono żadnego wpisu.' );
        return $c->redirect_to( Mojo::URL->new($wroc) );
    }
    my $n   = $c->zgloszenia->ustaw( $akcja, $c->operator, $c->dzis, @ids );
    $c->app->log->info( sprintf '%s (bor %s): %s %d/%d [%s]',
        $c->session('nazwa') // '', $c->operator, $akcja, $n, scalar @ids, join ',', @ids );
    $c->flash( komunikat => "$KOMUNIKAT{$akcja}: $n z " . scalar(@ids) . '.' );
    $c->redirect_to( Mojo::URL->new($wroc) );
}

1;
