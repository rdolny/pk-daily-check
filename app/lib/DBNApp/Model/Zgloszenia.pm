package DBNApp::Model::Zgloszenia;
use Mojo::Base -base, -signatures;

# Dostęp do tabeli dbn. Wszystkie wartości od użytkownika idą przez
# placeholdery; nazwy kolumn tylko z list poniżej.

has 'dbh';

# Stan wpisu wynika z kolumn lockbor, reqdate, skipdate, donedate.
# Wpis zamknięty przez skrypt (donedate bez lockbor) nie jest w triage.
our @STANY = (
    [ triage    => 'Triage',    'lockbor IS NULL AND donedate IS NULL AND skipdate IS NULL', 0 ],
    [ wybrane   => 'Wybrane',   'lockbor = ? AND reqdate IS NULL AND donedate IS NULL AND skipdate IS NULL', 1 ],
    [ zgloszone => 'Zgłoszone', 'lockbor = ? AND reqdate IS NOT NULL AND donedate IS NULL AND skipdate IS NULL', 1 ],
    [ pomijane  => 'Pomijane',  'lockbor = ? AND skipdate IS NOT NULL', 1 ],
    [ zrobione  => 'Zrobione',  'lockbor = ? AND donedate IS NOT NULL', 1 ],
);
our %STAN = map { $_->[0] => { nazwa => $_->[1], where => $_->[2], operator => $_->[3] } } @STANY;

# Kolumny, po których można filtrować (LIKE) i sortować
our @KOLUMNY = qw( bnid mms tworca haslo enter tag code info insdate reqdate skipdate donedate );
our %KOLUMNA = map { $_ => 1 } @KOLUMNY;

sub stany ($self) { [ map { { id => $_->[0], nazwa => $_->[1] } } @STANY ] }

sub _warunki ( $self, $q ) {
    my $stan = $STAN{ $q->{stan} } or die "Nieznany stan: $q->{stan}\n";
    my @where = ( $stan->{where} );
    my @bind  = $stan->{operator} ? ( $q->{operator} ) : ();

    if ( ( $q->{typ} // '' ) =~ /^[ab]$/ ) {
        push @where, 'bnid LIKE ?';
        push @bind,  "$q->{typ}%";
    }
    for my $kol ( grep { $KOLUMNA{$_} } sort keys %{ $q->{filtry} // {} } ) {
        my $v = $q->{filtry}{$kol};
        next unless defined $v && length $v;
        push @where, "$kol LIKE ?";
        push @bind,  $v;
    }
    for ( [ dodane_od => '>=' ], [ dodane_do => '<=' ] ) {
        my ( $k, $op ) = @$_;
        next unless ( $q->{$k} // '' ) =~ /^\d{4}-\d\d-\d\d$/;
        push @where, "insdate $op ?";
        push @bind,  $q->{$k};
    }
    for ( [ info => 'IN' ], [ bez => 'NOT IN' ] ) {
        my ( $klucz, $op ) = @$_;
        my @v = grep { length } @{ $q->{$klucz} // [] } or next;
        push @where, "info $op (" . join( ',', ('?') x @v ) . ')';
        push @bind,  @v;
    }
    return ( join( ' AND ', map {"($_)"} @where ), @bind );
}

# Lista wpisów; zwraca ( [wiersze], liczba wszystkich pasujących )
sub lista ( $self, %q ) {
    my ( $where, @bind ) = $self->_warunki( \%q );
    my $sort = $KOLUMNA{ $q{sort} // '' } ? $q{sort} : 'haslo';
    my $kier = ( $q{kier} // '' ) eq 'desc' ? 'DESC' : 'ASC';
    my ( $limit, $offset ) = ( int( $q{limit} // 1 ), int( $q{offset} // 0 ) );

    my ($ile) = $self->dbh->selectrow_array( "SELECT COUNT(*) FROM dbn WHERE $where", undef, @bind );
    my $wiersze = $self->dbh->selectall_arrayref( "
        SELECT  *
        FROM    dbn
        WHERE   $where
        ORDER BY $sort $kier, id
        LIMIT   $limit OFFSET $offset
    ", { Slice => {} }, @bind );
    return ( $wiersze, $ile );
}

# Liczba wpisów w każdym stanie (dla zakładek)
sub liczniki ( $self, $operator ) {
    my %l;
    for my $s (@STANY) {
        my ( $id, undef, $where, $op ) = @$s;
        ( $l{$id} ) = $self->dbh->selectrow_array(
            "SELECT COUNT(*) FROM dbn WHERE $where", undef, $op ? ($operator) : () );
    }
    return \%l;
}

# Typy błędów obecne w bazie: liczba wpisów w triage i wszystkich (każdy stan)
sub typy_bledow ($self) {
    return $self->dbh->selectall_arrayref( '
        SELECT  info,
                SUM(lockbor IS NULL AND donedate IS NULL AND skipdate IS NULL) AS triage,
                COUNT(*) AS ile
        FROM    dbn
        GROUP BY info
        ORDER BY info
    ', { Slice => {} } );
}

sub wpis ( $self, $id ) {
    return $self->dbh->selectrow_hashref( 'SELECT * FROM dbn WHERE id = ?', undef, $id );
}

# Otwarte wpisy do maila zbiorczego: wolne albo własne, nie pomijane i nie
# zamknięte; wg identyfikatorów albo wszystkie z rekordu (bnid). Kolejność:
# rekordy wg pierwszego wystąpienia na liście id (albo hasła), w rekordzie wg pola.
sub do_maila ( $self, $operator, %q ) {
    my ( $war, @b );
    if ( defined $q{bnid} ) {
        ( $war, @b ) = ( 'bnid = ?', $q{bnid} );
    }
    else {
        my @ids = grep {/^\d+$/} @{ $q{ids} // [] } or return [];
        ( $war, @b ) = ( 'id IN (' . join( ',', ('?') x @ids ) . ')', @ids );
    }
    my $w = $self->dbh->selectall_arrayref( "
        SELECT * FROM dbn
        WHERE $war AND donedate IS NULL AND skipdate IS NULL AND (lockbor IS NULL OR lockbor = ?)
        ORDER BY haslo, bnid, tag, code, info, id
    ", { Slice => {} }, @b, $operator );
    if ( $q{ids} ) {
        my %poz;
        my $i = 0;
        my %id_poz = map { $_ => $i++ } @{ $q{ids} };
        for (@$w) { $poz{ $_->{bnid} } = $id_poz{ $_->{id} } if !defined $poz{ $_->{bnid} } || $id_poz{ $_->{id} } < $poz{ $_->{bnid} } }
        $w = [ sort { $poz{ $a->{bnid} } <=> $poz{ $b->{bnid} } } @$w ];    # sort stabilny: pola zostają w kolejności
    }
    return $w;
}

# Liczba otwartych wpisów (wolnych albo własnych) w rekordach: { bnid => liczba }
sub bledy_rekordow ( $self, $operator, @bnid ) {
    @bnid or return {};
    my $w = $self->dbh->selectall_arrayref( '
        SELECT bnid, COUNT(*) FROM dbn
        WHERE donedate IS NULL AND skipdate IS NULL AND (lockbor IS NULL OR lockbor = ?)
          AND bnid IN (' . join( ',', ('?') x @bnid ) . ')
        GROUP BY bnid
    ', undef, $operator, @bnid );
    return { map { @$_ } @$w };
}

# Zmiana stanu. Operator może zmieniać tylko wpisy wolne albo swoje.
my %AKCJA = (
    wybierz   => 'lockbor = ? WHERE lockbor IS NULL AND donedate IS NULL',
    zwroc     => 'lockbor = NULL, reqdate = NULL, skipdate = NULL WHERE lockbor = ? AND donedate IS NULL',
    zgloszone => 'reqdate = ? WHERE lockbor = ? AND donedate IS NULL AND reqdate IS NULL',
    pomijaj   => 'skipdate = ? WHERE lockbor = ? AND donedate IS NULL AND skipdate IS NULL',
    zrobione  => 'donedate = ? WHERE lockbor = ? AND donedate IS NULL',
    # Błąd poprawiony w katalogu (sprawdzone w aktualnym rekordzie); wpis
    # wolny albo własny, lockbor bez zmian, jak przy zamykaniu przez skrypt
    zamknij   => 'donedate = ? WHERE (lockbor IS NULL OR lockbor = ?) AND donedate IS NULL',
    wyczysc   => 'reqdate = NULL, skipdate = NULL, donedate = NULL WHERE lockbor = ?',
);

sub akcje ($self) { [ sort keys %AKCJA ] }

# Zwraca liczbę zmienionych wpisów
sub ustaw ( $self, $akcja, $operator, $dzis, @ids ) {
    @ids = grep {/^\d+$/} @ids or return 0;
    # Zgłoszenie mailem zbiorczym: wolne wpisy zostają wybrane, a wszystkie
    # (swoje) dostają datę zgłoszenia
    if ( $akcja eq 'zglos' ) {
        my $in  = 'id IN (' . join( ',', ('?') x @ids ) . ')';
        my $dbh = $self->dbh;
        $dbh->begin_work;
        my $ok = eval {
            $dbh->do( "UPDATE dbn SET lockbor = ? WHERE lockbor IS NULL AND donedate IS NULL AND skipdate IS NULL AND $in",
                undef, $operator, @ids );
            my $n = $dbh->do( "UPDATE dbn SET reqdate = ? WHERE lockbor = ? AND donedate IS NULL AND skipdate IS NULL AND reqdate IS NULL AND $in",
                undef, $dzis, $operator, @ids );
            $dbh->commit;
            $n;
        };
        unless ( defined $ok ) { my $e = $@; $dbh->rollback; die $e }
        return $ok eq '0E0' ? 0 : $ok;
    }
    my $sql;
    my @bind;
    if ( $akcja eq 'usun' ) {
        $sql = 'DELETE FROM dbn WHERE (lockbor IS NULL OR lockbor = ?)';
        @bind = ($operator);
    }
    elsif ( my $set = $AKCJA{$akcja} ) {
        $sql  = "UPDATE dbn SET $set";
        @bind = $akcja =~ /^(zgloszone|pomijaj|zrobione|zamknij)$/ ? ( $dzis, $operator ) : ($operator);
    }
    else {
        die "Nieznana akcja: $akcja\n";
    }
    $sql .= ' AND id IN (' . join( ',', ('?') x @ids ) . ')';
    my $n = $self->dbh->do( $sql, undef, @bind, @ids );
    return $n eq '0E0' ? 0 : $n;
}

1;
