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
#   $pola_040     wiersze pola 040 (źródło katalogowania) do wypisania pod polami
#                 z błędem; puste, gdy błąd dotyczy 040 i w mailu zbiorczym
#                 (tam 040 jest raz przy rekordzie: $rekordy->[...]{pola_040})
#   $rekord       cały rekord jako tekst
#   $znaki        niewłaściwe znaki w $pola, np. "U+00A0 (twarda spacja)"
#   $grupy        przy błędzie „powtórzony ORCID”: [ { numer, ocena, inne =>
#                 [ { bnid, mms, tworca, haslo } ] } ] z ostatniego przebiegu
#   $podpis       imię i nazwisko zalogowanej osoby
#   $zbiorczy     1, gdy treść trafi do maila zbiorczego ($w_rekordzie to
#                 wtedy „w tym rekordzie”, a rekord jest nazwany w nagłówku)
#
# Mail zbiorczy (kilka wpisów): szablon _zbiorczy.txt, a w nim
#   $rekordy      [ { nr, w_rekordzie, aut, bnid, mms, haslo, tworca, pola_040,
#                     bledy => [ treść bez powitania i podpisu, ... ] } ]
#   $ile_bledow   liczba wpisów
#   $tematy       różne tematy maili pojedynczych
#   $objasnienia  objaśnienia powtarzające się przy kilku błędach (część
#                 szablonu po wierszu „---”), usunięte z $rekordy:
#                 [ { tekst, rekordy => [ nr ], pola => [ tag ], bledy => [ info ] } ]
#   $wspolne      1, gdy jest jedno objaśnienie dla wszystkich błędów
#   $podpis       jak wyżej

has 'katalog';
has adres => 'b.systemowy@bn.org.pl';
has 'powtorzone';    # DBNApp::Powtorzone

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
    elsif ( $info =~ /ORCID/ ) {
        # W 024 jest zwykle także VIAF
        @w = grep {/orc|[0-9]{4}-[0-9]{4}-[0-9]{3}/i} @pola;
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
sub przygotuj ( $self, $w, $rekord, $podpis, $zbiorczy = 0 ) {
    my $info  = $w->{info} // '';
    my $nazwa = $self->plik($info);
    my $plik  = path( $self->katalog, "$nazwa.txt" );
    $plik = path( $self->katalog, '_domyslny.txt' ) unless -f $plik;

    my @linie = split /\n/, $rekord // '';
    my $pole  = sub ($tag) { grep { substr( $_, 0, 3 ) eq $tag } @linie };
    my @pola  = _wiersze_bledu( $info, $w->{code}, $pole->( $w->{tag} // '' ) );
    my @pola_xml = _pola_xml_bledu( $info, $w );
    my @pola_040 = $zbiorczy || ( $w->{tag} // '' ) eq '040' ? () : $pole->('040');
    my %kody;
    $kody{$_} = 1 for map {/\[U\+([0-9A-F]{4,6})\]/g} @pola;
    my @znaki = map { "U+$_ (" . $self->nazwa_znaku($_) . ')' } sort keys %kody;

    my $aut = substr( $w->{bnid} // '', 0, 1 ) eq 'a' ? 1 : 0;
    my $w_rekordzie = $zbiorczy ? 'w tym rekordzie' : _w_rekordzie($w);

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
            pola_040    => \@pola_040,
            rekord      => $rekord,
            znaki       => \@znaki,
            grupy       => [
                $info eq 'powtórzony ORCID' && $self->powtorzone ? $self->powtorzone->grupy( $w->{bnid} // '' ) : ()
            ],
            podpis      => $podpis // '',
            zbiorczy    => $zbiorczy ? 1 : 0,
        }
    );
    my ( $temat, $tresc, $blad ) = _temat_tresc( $wynik, $plik );
    return { blad => $blad, szablon => $plik->basename } if $blad;
    # Wiersz „---” oddziela część o rekordzie od objaśnienia i prośby; w mailu
    # zbiorczym powtarzające się objaśnienia trafiają raz na koniec
    unless ($zbiorczy) {
        $tresc =~ s/^---[ \t]*\n//mg;
        $tresc =~ s/\n{3,}/\n\n/g;
    }
    return { %{ $self->_mail( $temat, $tresc ) }, szablon => $plik->basename, wlasny => $plik->basename ne '_domyslny.txt' };
}

sub _w_rekordzie ($w) {
    return substr( $w->{bnid} // '', 0, 1 ) eq 'a'
      ? "w rekordzie wzorcowym „$w->{haslo}” ($w->{bnid})"
      : "w rekordzie bibliograficznym $w->{bnid} ($w->{haslo})";
}

sub _temat_tresc ( $wynik, $plik ) {
    return ( undef, undef, "Błąd w szablonie $plik: $wynik" ) if ref $wynik;
    my ( $naglowek, $tresc ) = split /\n\s*\n/, $wynik, 2;
    my ($temat) = ( $naglowek // '' ) =~ /^Temat:\s*(.*)/;
    return ( undef, undef, "Szablon $plik nie zaczyna się od wiersza „Temat: …”" ) unless defined $temat;
    return ( trim($temat), trim( $tresc // '' ) . "\n" );
}

# Treść maila pojedynczego bez powitania i podpisu, od wielkiej litery,
# podzielona na ( część o rekordzie, objaśnienie ) wierszem „---”
sub _srodek ( $tresc, $podpis ) {
    my @l = split /\n/, trim($tresc);
    shift @l while @l && $l[0] =~ /^(Dzień dobry|Szanowni Państwo)\b.*,\s*$|^\s*$/;
    pop @l while @l && ( $l[-1] =~ /^\s*$/ || length($podpis) && trim( $l[-1] ) eq trim($podpis) );
    my $t = join "\n", @l;
    my ( $rekord, $objasnienie ) = split /^---[ \t]*$/m, $t, 2;
    $t =~ s/^---[ \t]*\n//mg;
    return ( ucfirst trim($rekord), trim( $objasnienie // '' ), ucfirst trim($t) );
}

# Mail zbiorczy z wpisów: [ [ wpis, rekord jako tekst ], ... ], w kolejności rekordów.
# Objaśnienie (część szablonu po „---”) powtarzające się dosłownie przy kilku
# błędach trafia raz na koniec, do $objasnienia; pozostałe zostają przy błędzie.
# Zwraca to samo co przygotuj, a przy błędach szablonów pojedynczych także
# bledy => [ "bnid info: komunikat" ].
sub zbiorczy ( $self, $wpisy, $podpis ) {
    $podpis //= '';
    my ( @rekordy, %rekord, @bledy, %tematy, @tematy, @czesci );
    for (@$wpisy) {
        my ( $w, $tekst ) = @$_;
        my $m = $self->przygotuj( $w, $tekst, $podpis, 1 );
        if ( $m->{blad} ) { push @bledy, "$w->{bnid} $w->{info}: $m->{blad}"; next }
        push @tematy, $m->{temat} unless $tematy{ $m->{temat} }++;
        my $r = $rekord{ $w->{bnid} } //= do {
            push @rekordy, {
                nr          => @rekordy + 1,
                w_rekordzie => _w_rekordzie($w),
                aut         => substr( $w->{bnid}, 0, 1 ) eq 'a' ? 1 : 0,
                ( map { $_ => $w->{$_} } qw( bnid mms haslo tworca ) ),
                pola_040    => [ grep { substr( $_, 0, 3 ) eq '040' } split /\n/, $tekst // '' ],
                bledy       => [],
            };
            $rekordy[-1];
        };
        my ( $o_rekordzie, $objasnienie, $calosc ) = _srodek( $m->{tresc}, $podpis );
        push @czesci, { rekord => $r, w => $w, tekst => $o_rekordzie, objasnienie => $objasnienie, calosc => $calosc };
    }

    my ( %ile, @objasnienia, %objasnienie );
    $ile{ $_->{objasnienie} }++ for grep { length $_->{objasnienie} } @czesci;
    for my $c (@czesci) {
        my $o = $c->{objasnienie};
        if ( length $o && $ile{$o} > 1 ) {
            my $x = $objasnienie{$o} //= do { push @objasnienia, { tekst => $o, rekordy => [], pola => [], bledy => [] }; $objasnienia[-1] };
            push @{ $x->{rekordy} }, $c->{rekord}{nr} unless grep { $_ == $c->{rekord}{nr} } @{ $x->{rekordy} };
            push @{ $x->{pola} },    $c->{w}{tag}     unless grep { $_ eq $c->{w}{tag} } @{ $x->{pola} };
            push @{ $x->{bledy} },   $c->{w}{info}    unless grep { $_ eq $c->{w}{info} } @{ $x->{bledy} };
            push @{ $c->{rekord}{bledy} }, $c->{tekst};
        }
        else {
            push @{ $c->{rekord}{bledy} }, $c->{calosc};
        }
    }
    # Objaśnienie wspólne dla wszystkich błędów: bez wskazania, czego dotyczy
    my $wszystkie = @objasnienia == 1 && $ile{ $objasnienia[0]{tekst} } == @czesci;

    my $plik = path( $self->katalog, '_zbiorczy.txt' );
    my $wynik = Mojo::Template->new( vars => 1, encoding => 'UTF-8' )->render_file(
        $plik,
        {
            rekordy     => \@rekordy,
            ile_bledow  => scalar @czesci,
            tematy      => \@tematy,
            objasnienia => \@objasnienia,
            wspolne     => $wszystkie ? 1 : 0,
            podpis      => $podpis,
        }
    );
    my ( $temat, $tresc, $blad ) = _temat_tresc( $wynik, $plik );
    return { blad => $blad, bledy => \@bledy, szablon => $plik->basename } if $blad;
    $tresc =~ s/\n{3,}/\n\n/g;
    return { %{ $self->_mail( $temat, $tresc ) }, szablon => $plik->basename, bledy => \@bledy };
}

sub _mail ( $self, $temat, $tresc ) {
    my $mailto = 'mailto:' . $self->adres . '?subject=' . url_escape( encode( "UTF-8", $temat ) );
    my $z_trescia = $mailto . '&body=' . url_escape( encode( "UTF-8", $tresc ) );
    return {
        temat   => $temat,
        tresc   => $tresc,
        do      => $self->adres,
        # Długie adresy mailto nie otwierają się w części programów pocztowych
        mailto        => length($z_trescia) <= 1800 ? $z_trescia : $mailto,
        pelny_mailto  => length($z_trescia) <= 1800,
    };
}

1;
