package DBNApp::Weryfikacja;
use Mojo::Base -base, -signatures;
use DBNApp::MARC;

# Sprawdza, czy błąd z wpisu w tabeli dbn nadal występuje w aktualnym
# rekordzie (BIB albo AUT) z isoalma.bn.org.pl. Kontrole są te same co
# w pk-daily-check.pl: skrypt jest wczytywany jako biblioteka (main() się
# nie uruchamia, gdy plik jest wczytany przez require).

has 'skrypt';    # ścieżka do pk-daily-check.pl

# Pola zasobów (BIB) mają w isoalma inną postać niż w zrzucie z
# data.bn.org.pl, a pola lokalne 9XX są różne w obu źródłach; błędów w nich
# nie da się sprawdzić.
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

sub niesprawdzalne ( $self, $tag, $typ = 'BIB' ) {
    return 1 if ( $tag // '' ) =~ /^9/;
    return $typ eq 'BIB' && $NIESPRAWDZALNE{ $tag // '' };
}

# Tekst z isoalma (zdekodowany) -> ( etykieta, [ [tag, treść], ... ] ) w postaci
# jak w zrzucie. Pole danych: "TAG WW _kwartość", kolejne podpola
# "       _kwartość", pole kontrolne "TAG     wartość". Wiersz, który nie pasuje
# do żadnego wzoru, to dalszy ciąg wartości ze znakiem nowej linii w środku.
sub parsuj ( $self, $tekst, $typ = 'BIB' ) {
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

    # Końcowe spacje etykiety i pól kontrolnych isoalma zapisuje jako ^
    $ldr =~ s/(\^+)\z/' ' x length $1/e;
    $_->[1] =~ s/(\^+)\z/' ' x length $1/e for grep { $_->[0] =~ /^00/ } @lista;

    my %p = map { $_->[0] => $_ } grep { $_->[0] =~ /^00[19]$/ } @lista;
    if ( $typ eq 'AUT' ) {
        # W isoalma 001 to MMS, identyfikator BN jest tylko w 035 "(PL)a...";
        # w zrzucie 001 to identyfikator BN, a 009 MMS. Pola lokalne 9XX
        # są tylko w isoalma.
        my ($id) = map { /\x1Fa\(PL\)(a[01][0-9]+)/ ? $1 : () } map { $_->[1] } grep { $_->[0] eq '035' } @lista;
        die "Brak identyfikatora BN w polu 035\n" unless $id;
        my $mms = $p{'001'} ? $p{'001'}[1] : '';
        @lista = grep { $_->[0] !~ /^9/ && $_->[0] ne '009' } @lista;
        if ( $p{'001'} ) { $p{'001'}[1] = $id } else { unshift @lista, [ '001', $id ] }
        my ($i008) = grep { $lista[$_][0] eq '008' } 0 .. $#lista;
        splice @lista, defined $i008 ? $i008 + 1 : @lista, 0, [ '009', $mms ];
    }
    else {
        # W isoalma 001 to MMS, a 009 identyfikator BN; w zrzucie odwrotnie
        ( $p{'001'}[1], $p{'009'}[1] ) = ( $p{'009'}[1], $p{'001'}[1] ) if $p{'001'} && $p{'009'};
    }
    return ( $ldr, \@lista );
}

# Poprawne ORCID w aktualnym rekordzie AUT; umiera, gdy rekordu nie da się
# odczytać albo jest to inny rekord. Pusta odpowiedź (brak rekordu): pusta lista.
sub orcidy ( $self, $bnid, $tekst ) {
    return () unless defined $tekst && $tekst =~ /\S/;
    $self->wczytaj;
    my ( $ldr, $lista ) = $self->parsuj( $tekst, 'AUT' );
    my $r = main::rekord( 'AUT', $ldr, $lista, [], 1 ) or die "Rekord bez identyfikatora BN\n";
    die "Pobrano inny rekord ($r->{id} zamiast $bnid)\n" if $r->{id} ne $bnid;
    return main::orcidy($r);
}

# $w: wpis z dbn; $tekst: odpowiedź isoalma (zdekodowana).
# Zwraca { stan, komunikat, rekord, f005 }; stan: jest, naprawiony,
# brak_rekordu, niesprawdzalny, blad; przy błędzie „powtórzony ORCID” także
# grupa: trzeba jeszcze sprawdzić pozostałe rekordy z numerami z listy numery
sub sprawdz ( $self, $w, $tekst ) {
    return { stan => 'brak_rekordu', komunikat => 'Rekordu nie ma w katalogu (isoalma zwraca pustą odpowiedź).' }
      unless defined $tekst && $tekst =~ /\S/;

    my $wynik = eval {
        $self->wczytaj;
        my $typ = substr( $w->{bnid} // '', 0, 1 ) eq 'a' ? 'AUT' : 'BIB';
        my ( $ldr, $lista ) = $self->parsuj( $tekst, $typ );
        my $r = main::rekord( $typ, $ldr, $lista, [], 1 )
          or die "Rekord bez identyfikatora BN\n";
        die "Pobrano inny rekord ($r->{id} zamiast $w->{bnid})\n" if $r->{id} ne $w->{bnid};

        my %jest  = map { $_->[0] => 1 } main::sprawdz($r);
        my $klucz = main::klucz( map { $_ // '' } @$w{qw( bnid tag code info )} );
        my $oznacz = $w->{info} =~ /^(błędne kodowanie znaków|znak kontrolny|znak niewidoczny|nietypowa spacja)$/ ? 1 : 0;
        my %w = (
            rekord => DBNApp::MARC::xml_na_tekst( main::xml( $r, $oznacz ) ),
            f005   => $r->{pola}{'005'} ? $r->{pola}{'005'}[0][1] : '',
        );
        if ( $self->niesprawdzalne( $w->{tag}, $typ ) ) {
            return {
                %w,
                stan      => 'niesprawdzalny',
                komunikat => "Pole $w->{tag} ma w isoalma inną postać niż w zrzucie; błędu nie da się sprawdzić.",
            };
        }
        if ( $w->{info} eq 'powtórzony ORCID' ) {
            my @numery = main::orcidy($r);
            return { %w, stan => 'grupa', numery => \@numery } if @numery;
        }
        return $jest{$klucz}
          ? { %w, stan => 'jest',      komunikat => 'Błąd nadal występuje.' }
          : { %w, stan => 'naprawiony', komunikat => 'Błędu już nie ma w aktualnym rekordzie.' };
    };
    return $wynik // { stan => 'blad', komunikat => "Nie udało się sprawdzić rekordu: $@" };
}

1;
