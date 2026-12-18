package DBNApp::Weryfikacja;
use Mojo::Base -base, -signatures;
use DBNApp::MARC;

# Sprawdza, czy błąd z wpisu w tabeli dbn nadal występuje w aktualnym
# rekordzie bibliograficznym z isoalma.bn.org.pl. Kontrole są te same co
# w pk-daily-check.pl: skrypt jest wczytywany jako biblioteka (main() się
# nie uruchamia, gdy plik jest wczytany przez require).

has 'skrypt';    # ścieżka do pk-daily-check.pl

# Pola zasobów mają w isoalma inną postać niż w zrzucie z data.bn.org.pl,
# a pól lokalnych 9XX w isoalma nie ma; błędów w nich nie da się sprawdzić.
my %NIESPRAWDZALNE = map { $_ => 1 } qw( 852 853 854 855 863 864 865 866 867 868 876 877 878 );

sub wczytaj ($self) {
    state %wczytane;
    my $plik = $self->skrypt;
    return 1 if $wczytane{$plik};
    my @warstwy = map { [ PerlIO::get_layers($_) ] } \*STDIN, \*STDOUT, \*STDERR;
    {
        package main;
        require $plik;
    }
    # Skrypt ustawia "use open :std :encoding(UTF-8)"; przywracamy warstwy,
    # bo Mojo::Log pisze na STDERR już zakodowane bajty
    for my $fh ( \*STDIN, \*STDOUT, \*STDERR ) {
        my $w = shift @warstwy;
        binmode $fh;
        binmode $fh, ":$_" for grep { !/^(unix|perlio|stdio|crlf)$/ } @$w;
    }
    return $wczytane{$plik} = 1;
}

sub niesprawdzalne ( $self, $tag ) { $NIESPRAWDZALNE{ $tag // '' } || ( $tag // '' ) =~ /9/ }

# Tekst z isoalma (zdekodowany) -> [ etykieta, [ [tag, treść], ... ] ].
# Pole danych: "TAG WW _kwartość", kolejne podpola "       _kwartość",
# pole kontrolne "TAG     wartość". Wiersz, który nie pasuje do żadnego
# wzoru, to dalszy ciąg wartości ze znakiem nowej linii w środku.
sub parsuj ( $self, $tekst ) {
    $tekst =~ s/\r?\n\z//;
    my ( $ldr, @lista );
    for my $l ( split /\r?\n/, $tekst ) {
        if    ( !defined $ldr && $l =~ /^LDR (.*)$/ )       { $ldr = $1 }
        elsif ( @lista && $l =~ /^ {7}_(.)(.*)$/s )        { $lista[-1][1] .= "\x1F$1$2" }
        elsif ( $l =~ /^(\S{3}) (..) _(.)(.*)$/s )          { push @lista, [ $1, "$2\x1F$3$4" ] }
        elsif ( $l =~ /^(\S{3}) {5}(.*)$/s )                { push @lista, [ $1, $2 ] }
        elsif (@lista)                                      { $lista[-1][1] .= "\n$l" }
        else                                                { die "Nieczytelny początek rekordu\n" }
    }
    die "Brak etykiety rekordu (LDR)\n" unless defined $ldr;

    # W isoalma 001 to MMS, a 009 identyfikator BN; w zrzucie odwrotnie
    my %p = map { $_->[0] => $_ } grep { $_->[0] =~ /^00[19]$/ } @lista;
    ( $p{'001'}[1], $p{'009'}[1] ) = ( $p{'009'}[1], $p{'001'}[1] ) if $p{'001'} && $p{'009'};
    return ( $ldr, \@lista );
}

# $w: wpis z dbn; $tekst: odpowiedź isoalma (zdekodowana).
# Zwraca { stan, komunikat, rekord, f005 }; stan: jest, naprawiony,
# brak_rekordu, niesprawdzalny, blad
sub sprawdz ( $self, $w, $tekst ) {
    return { stan => 'brak_rekordu', komunikat => 'Rekordu nie ma w katalogu (isoalma zwraca pustą odpowiedź).' }
      unless defined $tekst && $tekst =~ /\S/;

    my $wynik = eval {
        $self->wczytaj;
        my ( $ldr, $lista ) = $self->parsuj($tekst);
        my $r = main::rekord( 'BIB', $ldr, $lista, [], 1 )
          or die "Rekord bez identyfikatora BN w polu 009\n";
        die "Pobrano inny rekord ($r->{id} zamiast $w->{bnid})\n" if $r->{id} ne $w->{bnid};

        my %jest  = map { $_->[0] => 1 } main::sprawdz($r);
        my $klucz = main::klucz( map { $_ // '' } @$w{qw( bnid tag code info )} );
        my $oznacz = $w->{info} =~ /^(błędne kodowanie znaków|znak kontrolny|znak niewidoczny|nietypowa spacja)$/ ? 1 : 0;
        my %w = (
            rekord => DBNApp::MARC::xml_na_tekst( main::xml( $r, $oznacz ) ),
            f005   => $r->{pola}{'005'} ? $r->{pola}{'005'}[0][1] : '',
        );
        if ( $self->niesprawdzalne( $w->{tag} ) ) {
            return {
                %w,
                stan      => 'niesprawdzalny',
                komunikat => "Pole $w->{tag} ma w isoalma inną postać niż w zrzucie; błędu nie da się sprawdzić.",
            };
        }
        return $jest{$klucz}
          ? { %w, stan => 'jest',      komunikat => 'Błąd nadal występuje.' }
          : { %w, stan => 'naprawiony', komunikat => 'Błędu już nie ma w aktualnym rekordzie.' };
    };
    return $wynik // { stan => 'blad', komunikat => "Nie udało się sprawdzić rekordu: $@" };
}

1;
