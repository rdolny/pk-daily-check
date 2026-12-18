package DBNApp::Model::Statystyka;
use Mojo::Base -base, -signatures;
use Time::Local ();

# Zestawienia do strony „Statystyka”. Stan wpisu jak w zakładkach listy;
# dodatkowo „zamknięte bez wyboru”: donedate bez lockbor (skrypt albo
# przycisk „Zamknij naprawione” przy wpisie z Triage).

has 'dbh';

our @STANY = (
    [ triage    => 'Triage' ],
    [ wybrane   => 'Wybrane' ],
    [ zgloszone => 'Zgłoszone' ],
    [ pomijane  => 'Pomijane' ],
    [ zrobione  => 'Zrobione' ],
    [ zamkniete => 'Zamknięte bez wyboru' ],
);

my $STAN = q{
    CASE
        WHEN skipdate IS NOT NULL                       THEN 'pomijane'
        WHEN donedate IS NOT NULL AND lockbor IS NOT NULL THEN 'zrobione'
        WHEN donedate IS NOT NULL                       THEN 'zamkniete'
        WHEN lockbor IS NULL                            THEN 'triage'
        WHEN reqdate IS NOT NULL                        THEN 'zgloszone'
        ELSE                                                 'wybrane'
    END
};
my $OTWARTY = 'donedate IS NULL AND skipdate IS NULL';

# Filtry: { typ => 'a'|'b', tworca => wzorzec LIKE, info => typ błędu,
#           dodane_od, dodane_do => RRRR-MM-DD (data dodania wpisu) };
# zamiast hasha można podać sam typ. Zwraca ( warunek SQL, wartości ).
sub _filtr ($f) {
    $f = { typ => $f } unless ref $f;
    my ( @w, @b );
    if ( ( $f->{typ} // '' ) =~ /^([ab])$/ ) { push @w, 'bnid LIKE ?'; push @b, "$1%" }
    if ( length( $f->{tworca} // '' ) )      { push @w, 'tworca LIKE ?'; push @b, $f->{tworca} }
    if ( length( $f->{info} // '' ) )        { push @w, 'info = ?'; push @b, $f->{info} }
    for ( [ dodane_od => '>=' ], [ dodane_do => '<=' ] ) {
        my ( $k, $op ) = @$_;
        if ( ( $f->{$k} // '' ) =~ /^\d{4}-\d\d-\d\d$/ ) { push @w, "insdate $op ?"; push @b, $f->{$k} }
    }
    return ( @w ? join( ' AND ', @w ) : '1 = 1', @b );
}

# { a|b => { info => { stan => liczba } } }
sub stan_wg_bledu ( $self, $f ) {
    my ( $w, @b ) = _filtr($f);
    my %s;
    my $sth = $self->dbh->prepare( "
        SELECT  SUBSTR(bnid, 1, 1) AS t, info, $STAN AS stan, COUNT(*) AS ile
        FROM    dbn
        WHERE   $w
        GROUP BY t, info, stan
    " );
    $sth->execute(@b);
    while ( my $r = $sth->fetchrow_hashref ) {
        $s{ $r->{t} }{ $r->{info} // '' }{ $r->{stan} } += $r->{ile};
    }
    return \%s;
}

# Wpisy w Triage wg twórcy: [ { tworca, a, b, razem } ] malejąco
sub tworcy ( $self, $f ) {
    my ( $w, @b ) = _filtr($f);
    my %t;
    my $sth = $self->dbh->prepare( "
        SELECT  tworca, SUBSTR(bnid, 1, 1) AS t, COUNT(*) AS ile
        FROM    dbn
        WHERE   $OTWARTY AND lockbor IS NULL AND $w
        GROUP BY tworca, t
    " );
    $sth->execute(@b);
    while ( my $r = $sth->fetchrow_hashref ) {
        my $x = $t{ $r->{tworca} // '' } //= { tworca => $r->{tworca} // '', a => 0, b => 0, razem => 0 };
        $x->{ $r->{t} } += $r->{ile};
        $x->{razem} += $r->{ile};
    }
    return [ sort { $b->{razem} <=> $a->{razem} || $a->{tworca} cmp $b->{tworca} } values %t ];
}

# Wszystkie wpisy wg twórcy i stanu (AUT i BIB razem):
# [ { tworca, stany => { stan => liczba }, razem } ] malejąco wg liczby wpisów
sub tworcy_stany ( $self, $f ) {
    my ( $w, @b ) = _filtr($f);
    my %t;
    my $sth = $self->dbh->prepare( "
        SELECT tworca, $STAN AS stan, COUNT(*) AS ile FROM dbn WHERE $w GROUP BY tworca, stan
    " );
    $sth->execute(@b);
    while ( my $r = $sth->fetchrow_hashref ) {
        my $x = $t{ $r->{tworca} // '' } //= { tworca => $r->{tworca} // '', stany => {}, razem => 0 };
        $x->{stany}{ $r->{stan} } += $r->{ile};
        $x->{razem} += $r->{ile};
    }
    return [ sort { $b->{razem} <=> $a->{razem} || $a->{tworca} cmp $b->{tworca} } values %t ];
}

# Dzień po dniu od $od do $do (RRRR-MM-DD), także dni bez zmian:
# [ { dzien, dodane, zrobione, zamkniete, pominiete, otwarte } ].
# „otwarte” to liczba otwartych wpisów na koniec dnia, liczona od początku
# danych (wpisy usunięte z bazy nie są liczone).
sub przeplyw ( $self, $f, $od, $do ) {
    my ( $w, @b ) = _filtr($f);
    my %d;
    for (
        [ insdate  => dodane    => '1 = 1' ],
        [ donedate => zrobione  => 'lockbor IS NOT NULL AND skipdate IS NULL' ],
        [ donedate => zamkniete => 'lockbor IS NULL AND skipdate IS NULL' ],
        [ skipdate => pominiete => '1 = 1' ],
      )
    {
        my ( $kol, $nazwa, $war ) = @$_;
        my $sth = $self->dbh->prepare( "
            SELECT $kol AS dzien, COUNT(*) AS ile FROM dbn
            WHERE $kol IS NOT NULL AND $war AND $w GROUP BY $kol
        " );
        $sth->execute(@b);
        while ( my $r = $sth->fetchrow_hashref ) { $d{ $r->{dzien} }{$nazwa} += $r->{ile} }
    }

    my $otwarte = 0;
    for my $dzien ( sort grep { $_ lt $od } keys %d ) {
        my $x = $d{$dzien};
        $otwarte += ( $x->{dodane} // 0 ) - ( $x->{zrobione} // 0 ) - ( $x->{zamkniete} // 0 ) - ( $x->{pominiete} // 0 );
    }
    my @dni;
    for my $dzien ( _dni_okresu( $od, $do ) ) {
        my %x = map { $_ => $d{$dzien}{$_} // 0 } qw( dodane zrobione zamkniete pominiete );
        $otwarte += $x{dodane} - $x{zrobione} - $x{zamkniete} - $x{pominiete};
        push @dni, { dzien => $dzien, %x, otwarte => $otwarte };
    }
    return \@dni;
}

sub _czas ($dzien) {
    my ( $r, $m, $d ) = split /-/, $dzien;
    return Time::Local::timegm( 0, 0, 12, $d, $m - 1, $r );
}

sub _dni_okresu ( $od, $do ) {
    my @dni;
    for ( my $t = _czas($od) ; ; $t += 86400 ) {
        my @g = gmtime $t;
        my $dzien = sprintf '%04d-%02d-%02d', $g[5] + 1900, $g[4] + 1, $g[3];
        last if $dzien gt $do || @dni > 3700;
        push @dni, $dzien;
    }
    return @dni;
}

# Pierwszy dzień z danymi (do domyślnego okresu)
sub pierwszy_dzien ($self) {
    my ($d) = $self->dbh->selectrow_array('SELECT MIN(insdate) FROM dbn');
    return $d;
}

# Podsumowanie: dodane, otwarte, w triage, zamknięte w okresie, średni czas zamknięcia (dni)
# (otwarte, triage i dodane wg pełnego filtru, z datą dodania; zamknięte w
# okresie bez względu na datę dodania)
sub podsumowanie ( $self, $f, $od, $do ) {
    my ( $w, @b ) = _filtr($f);
    my %p;
    @p{qw( dodane otwarte triage )} = $self->dbh->selectrow_array( "
        SELECT COUNT(*), SUM($OTWARTY), SUM($OTWARTY AND lockbor IS NULL) FROM dbn WHERE $w
    ", undef, @b );
    my %baza = ref $f ? %$f : ( typ => $f );
    delete @baza{qw( dodane_od dodane_do )};
    ( $w, @b ) = _filtr( \%baza );
    my $sth = $self->dbh->prepare( "
        SELECT insdate, donedate FROM dbn
        WHERE $w AND donedate BETWEEN ? AND ? AND skipdate IS NULL
    " );
    $sth->execute( @b, $od, $do );
    my ( $n, $suma ) = ( 0, 0 );
    while ( my ( $ins, $done ) = $sth->fetchrow_array ) {
        $n++;
        $suma += ( _czas($done) - _czas($ins) ) / 86400;
    }
    $p{zamkniete}   = $n;
    $p{sredni_czas} = $n ? $suma / $n : undef;
    $p{$_} //= 0 for qw( dodane otwarte triage );
    return \%p;
}

# Operatorzy: [ { lockbor, wybrane, zgloszone, pomijane, zrobione, zrobione_w_okresie } ]
sub operatorzy ( $self, $f, $od, $do ) {
    my ( $w, @b ) = _filtr($f);
    my %o;
    my $sth = $self->dbh->prepare( "
        SELECT lockbor, $STAN AS stan, COUNT(*) AS ile,
               SUM(donedate BETWEEN ? AND ? AND skipdate IS NULL) AS w_okresie
        FROM dbn WHERE lockbor IS NOT NULL AND $w GROUP BY lockbor, stan
    " );
    $sth->execute( $od, $do, @b );
    while ( my $r = $sth->fetchrow_hashref ) {
        my $x = $o{ $r->{lockbor} } //= { lockbor => $r->{lockbor} };
        $x->{ $r->{stan} } += $r->{ile};
        $x->{zrobione_w_okresie} += $r->{w_okresie} // 0;
    }
    return [ sort { ( $b->{zrobione} // 0 ) <=> ( $a->{zrobione} // 0 ) } values %o ];
}

# Otwarte wpisy tego samego rekordu, pola i podpola z różnymi błędami:
# [ { bnid, tag, code, bledy => [ info, ... ] } ]
sub duplikaty ( $self, $f ) {
    my ( $w, @b ) = _filtr($f);
    my $wiersze = $self->dbh->selectall_arrayref( "
        SELECT bnid, tag, code, GROUP_CONCAT(info) AS bledy FROM dbn
        WHERE $OTWARTY AND $w
        GROUP BY bnid, tag, code
        HAVING COUNT(*) > 1
        ORDER BY bnid, tag, code
    ", { Slice => {} }, @b );
    $_->{bledy} = [ sort split /,/, $_->{bledy} // '' ] for @$wiersze;
    return $wiersze;
}

1;
