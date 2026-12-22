package DBNApp::Powtorzone;
use Mojo::Base -base, -signatures;

# Grupy rekordów z tym samym ORCID z ostatniego przebiegu pk-daily-check.pl
# (kontrola/RRRR-MM-DD/AUT-powtorzone.tsv). Kolumny: rodzaj, wartość, ocena,
# id, mms, data z 008, twórca, hasło.

has 'katalog';    # katalog kontrola/

sub _plik ($self) {
    my ($p) = sort { $b cmp $a } glob $self->katalog . '/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/AUT-powtorzone.tsv';
    return $p;
}

# Dane z pliku, czytane ponownie dopiero, gdy pojawi się nowszy
sub _dane ($self) {
    my $plik = $self->_plik // return { dzien => undef, grupy => {}, rekordy => {} };
    my $wersja = join ' ', $plik, ( stat $plik )[ 7, 9 ];
    return $self->{dane} if $self->{dane} && $self->{dane}{wersja} eq $wersja;

    my ( %grupy, %rekordy );
    open my $f, '<:encoding(UTF-8)', $plik or die "$plik: $!\n";
    while ( my $l = <$f> ) {
        chomp $l;
        my ( $rodzaj, $numer, $ocena, $bnid, $mms, undef, $tworca, $haslo ) = split /\t/, $l, -1;
        next unless $rodzaj eq 'ORCID';
        my $g = $grupy{$numer} //= { numer => $numer, ocena => $ocena, rekordy => [] };
        push @{ $g->{rekordy} }, { bnid => $bnid, mms => $mms, tworca => $tworca, haslo => $haslo };
        push @{ $rekordy{$bnid} }, $numer;
    }
    my ($dzien) = $plik =~ m{/([0-9-]{10})/[^/]+\z};
    return $self->{dane} = { wersja => $wersja, dzien => $dzien, grupy => \%grupy, rekordy => \%rekordy };
}

# Dzień przebiegu, z którego pochodzą grupy, albo undef
sub dzien ($self) { $self->_dane->{dzien} }

# Pozostałe rekordy z danym numerem: { numer, ocena, inne => [ { bnid, mms, tworca, haslo } ] } albo undef
sub grupa ( $self, $numer, $bnid ) {
    my $g = $self->_dane->{grupy}{$numer} or return undef;
    return { %$g{qw( numer ocena )}, inne => [ grep { $_->{bnid} ne $bnid } @{ $g->{rekordy} } ] };
}

# Grupy, do których rekord należał w ostatnim przebiegu
sub grupy ( $self, $bnid ) {
    return map { $self->grupa( $_, $bnid ) } @{ $self->_dane->{rekordy}{$bnid} // [] };
}

1;
