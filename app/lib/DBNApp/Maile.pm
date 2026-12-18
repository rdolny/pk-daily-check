package DBNApp::Maile;
use Mojo::Base -base, -signatures;
use Mojo::File qw( path );
use Mojo::Template;
use Mojo::Util qw( trim url_escape encode );
use charnames ();
use DBNApp::MARC;

# Szablony maili: katalog/<nazwa-bledu>.txt, np. "cyfry w 100$a" -> cyfry-w-100-a.txt.
# Pierwszy wiersz: "Temat: ...", potem pusty wiersz i treść.
# Gdy szablonu brak, używany jest _domyslny.txt.
#
# Zmienne w szablonie (Mojo::Template, wiersze z % to kod Perla):
#   $w            wpis z tabeli dbn (bnid, mms, haslo, tworca, enter, tag, code, info, ...)
#   $aut          1 dla rekordu wzorcowego, 0 dla bibliograficznego
#   $w_rekordzie  np. "w rekordzie bibliograficznym b100... (Tytuł)"
#   $pola         wiersze MARC pola z błędem (tylko te, których błąd dotyczy)
#   $pola_xml     pola z błędem z podziałem na podpola, jak w MARCXML:
#                 [ { tag, ind1, ind2, podpola => [ { code, tekst, blad } ] } ];
#                 blad = 1 przy podpolu, którego dotyczy błąd
#   $pole         funkcja: $pole->('008') zwraca wiersze danego pola
#   $rekord       cały rekord jako tekst
#   $znaki        niewłaściwe znaki w $pola, np. "U+00A0 (twarda spacja)"
#   $podpis       imię i nazwisko zalogowanej osoby

has 'katalog';
has adres => 'b.systemowy@bn.org.pl';

# Typy błędów, przy których w rekordzie znaki są zapisane jako [U+XXXX]
my %ZNAKI = map { $_ => 1 } ( 'błędne kodowanie znaków', 'znak kontrolny', 'znak niewidoczny', 'nietypowa spacja' );

my %NAZWA_ZNAKU = (
    '0009' => 'tabulator',
    '000A' => 'nowy wiersz',
    '000D' => 'powrót karetki',
    '00A0' => 'twarda spacja',
    '00AD' => 'miękki łącznik',
    '2002' => 'spacja półfiretowa',
    '2003' => 'spacja firetowa',
    '2007' => 'spacja cyfrowa',
    '2008' => 'spacja interpunkcyjna',
    '2009' => 'cienka spacja',
    '200A' => 'bardzo cienka spacja',
    '200B' => 'spacja o zerowej szerokości',
    '200C' => 'rozdzielacz o zerowej szerokości',
    '200D' => 'łącznik o zerowej szerokości',
    '200E' => 'znak kierunku od lewej do prawej',
    '200F' => 'znak kierunku od prawej do lewej',
    '2060' => 'łącznik słów',
    '202F' => 'wąska twarda spacja',
    '3000' => 'spacja ideograficzna',
    'FEFF' => 'BOM / niełamliwa spacja o zerowej szerokości',
    'FFFD' => 'znak zastępczy – uszkodzony znak',
    '202A' => 'znak sterujący kierunkiem pisma',
    '202B' => 'znak sterujący kierunkiem pisma',
    '202C' => 'znak sterujący kierunkiem pisma',
    '202D' => 'znak sterujący kierunkiem pisma',
    '202E' => 'znak sterujący kierunkiem pisma',
    '2066' => 'znak sterujący kierunkiem pisma',
    '2067' => 'znak sterujący kierunkiem pisma',
    '2068' => 'znak sterujący kierunkiem pisma',
    '2069' => 'znak sterujący kierunkiem pisma',
);

sub plik ( $self, $info ) {
    my $nazwa = lc( $info // '' );
    $nazwa =~ tr/ąćęłńóśźż/acelnoszz/;
    $nazwa =~ s/[^a-z0-9]+/-/g;
    $nazwa =~ s/^-|-$//g;
    return $nazwa;
}

sub nazwa_znaku ( $self, $kod ) {
    return $NAZWA_ZNAKU{$kod} if $NAZWA_ZNAKU{$kod};
    my $n = hex $kod;
    return 'znak z obszaru prywatnego Unicode' if $n >= 0xE000 && $n <= 0xF8FF || $n >= 0xF0000;
    return 'znak sterujący'                    if $n < 0x20 || $n >= 0x7F && $n <= 0x9F;
    return lc( charnames::viacode($n) // 'nieznany znak' );
}

# Wiersze pola, których dotyczy błąd; gdy filtr nic nie zostawi, wszystkie
sub _wiersze_bledu ( $info, $code, @pola ) {
    my @w;
    if ( $ZNAKI{$info} ) {
        @w = grep {/\[U\+[0-9A-F]{4,6}\]/} @pola;
    }
    elsif ( ( $code // '' ) =~ /^[a-z0-9]$/ ) {
        my $ile = sub ($l) { scalar( () = $l =~ /(?:^| )\$$code /g ) };
        @w = $info eq 'brak wymaganego podpola' ? grep { $ile->($_) == 0 } @pola
           : $info eq 'wielokrotne podpole'     ? grep { $ile->($_) > 1 } @pola
           :                                      grep { $ile->($_) > 0 } @pola;
    }
    return @w ? @w : @pola;
}

# Pola z XML-a z oznaczonym podpolem błędu; tylko pola, w których błąd jest
sub _pola_xml_bledu ( $info, $w ) {
    my @pola = DBNApp::MARC::pola_z_xml( $w->{xml}, $w->{tag} // '' ) or return ();
    my $code = $w->{code} // '';
    my $blad =
        $ZNAKI{$info}               ? sub ($sf) { $sf->{tekst} =~ /\[U\+[0-9A-F]{4,6}\]/ }
      : $info eq 'dolar w podpolu'  ? sub ($sf) {
            ( $sf->{code} eq $code || $code !~ /^[0-9a-z]$/ ) && $sf->{tekst} =~ / \$[0-9a-z] / }
      : $code =~ /^[a-z0-9]$/       ? sub ($sf) { $sf->{code} eq $code }
      :                               sub ($sf) {0};
    for my $p (@pola) {
        $_->{blad} = $blad->($_) ? 1 : 0 for @{ $p->{podpola} };
    }
    my @z_bledem = grep { grep { $_->{blad} } @{ $_->{podpola} } } @pola;
    return @z_bledem ? @z_bledem : @pola;
}

# Zwraca { temat, tresc, do, mailto, szablon, blad }
sub przygotuj ( $self, $w, $rekord, $podpis ) {
    my $info  = $w->{info} // '';
    my $nazwa = $self->plik($info);
    my $plik  = path( $self->katalog, "$nazwa.txt" );
    $plik = path( $self->katalog, '_domyslny.txt' ) unless -f $plik;

    my @linie = split /\n/, $rekord // '';
    my $pole  = sub ($tag) { grep { substr( $_, 0, 3 ) eq $tag } @linie };
    my @pola  = _wiersze_bledu( $info, $w->{code}, $pole->( $w->{tag} // '' ) );
    my @pola_xml = _pola_xml_bledu( $info, $w );
    my %kody;
    $kody{$_} = 1 for map {/\[U\+([0-9A-F]{4,6})\]/g} @pola;
    my @znaki = map { "U+$_ (" . $self->nazwa_znaku($_) . ')' } sort keys %kody;

    my $aut = substr( $w->{bnid} // '', 0, 1 ) eq 'a' ? 1 : 0;
    my $w_rekordzie = $aut
      ? "w rekordzie wzorcowym „$w->{haslo}” ($w->{bnid})"
      : "w rekordzie bibliograficznym $w->{bnid} ($w->{haslo})";

    my $mt = Mojo::Template->new( vars => 1, encoding => 'UTF-8' );
    my $wynik = $mt->render_file(
        $plik,
        {
            w           => $w,
            aut         => $aut,
            w_rekordzie => $w_rekordzie,
            pola        => \@pola,
            pola_xml    => \@pola_xml,
            pole        => $pole,
            rekord      => $rekord,
            znaki       => \@znaki,
            podpis      => $podpis // '',
        }
    );
    return { blad => "Błąd w szablonie $plik: $wynik", szablon => $plik->basename } if ref $wynik;

    my ( $naglowek, $tresc ) = split /\n\s*\n/, $wynik, 2;
    my ($temat) = ( $naglowek // '' ) =~ /^Temat:\s*(.*)/;
    return { blad => "Szablon $plik nie zaczyna się od wiersza „Temat: …”", szablon => $plik->basename }
      unless defined $temat;
    $tresc = trim( $tresc // '' ) . "\n";

    my $mailto = 'mailto:' . $self->adres . '?subject=' . url_escape( encode( "UTF-8", $temat ) );
    my $z_trescia = $mailto . '&body=' . url_escape( encode( "UTF-8", $tresc ) );
    return {
        temat   => trim($temat),
        tresc   => $tresc,
        do      => $self->adres,
        szablon => $plik->basename,
        wlasny  => $plik->basename ne '_domyslny.txt',
        # Długie adresy mailto nie otwierają się w części programów pocztowych
        mailto        => length($z_trescia) <= 1800 ? $z_trescia : $mailto,
        pelny_mailto  => length($z_trescia) <= 1800,
    };
}

1;
