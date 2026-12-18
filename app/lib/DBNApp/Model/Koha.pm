package DBNApp::Model::Koha;
use Mojo::Base -base, -signatures;
use Crypt::Eksblowfish::Bcrypt ();
use Encode qw( encode );

# Logowanie kontem czytelnika Koha (tabela borrowers, hasło bcrypt)

has 'dbh';

# Zwraca { borrowernumber, nazwa } albo undef
sub zaloguj ( $self, $login, $haslo ) {
    return undef unless length( $login // '' ) && length( $haslo // '' );
    my $u = $self->dbh->selectrow_hashref( '
        SELECT  password, borrowernumber, firstname, surname
        FROM    borrowers
        WHERE   userid = ?
    ', undef, $login ) or return undef;
    my $zapisany = $u->{password} // '';
    return undef unless $zapisany =~ /^\$2[aby]?\$\d\d\$/;
    return undef unless _rowne( Crypt::Eksblowfish::Bcrypt::bcrypt( encode( "UTF-8", $haslo ), $zapisany ), $zapisany );
    return {
        borrowernumber => $u->{borrowernumber},
        nazwa          => join( ' ', grep {length} $u->{firstname} // '', $u->{surname} // '' ),
    };
}

# Porównanie w stałym czasie
sub _rowne ( $x, $y ) {
    return 0 unless length $x == length $y;
    my $r = 0;
    $r |= ord( substr $x, $_, 1 ) ^ ord( substr $y, $_, 1 ) for 0 .. length($x) - 1;
    return $r == 0;
}

1;
