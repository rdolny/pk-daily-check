package DBNApp::MARC;
use v5.36;
use MARC::Record;
use MARC::File::XML ( BinaryEncoding => 'utf8' );

# MARCXML z kolumny dbn.xml jako tekst: jedno pole w wierszu,
# np. "100 1  $a Kowalski, Jan $d 1900-1980"
sub xml_na_tekst ($xml) {
    return '' unless defined $xml && length $xml;
    my $rec = eval { MARC::Record->new_from_xml( $xml, 'UTF-8' ) }
      or return "Nie udało się odczytać XML: $@";
    my @w = ( 'LDR ' . $rec->leader );
    for my $f ( $rec->fields ) {
        if ( $f->is_control_field ) {
            push @w, $f->tag . ' ' . $f->data;
        }
        else {
            push @w, join ' ', $f->tag, $f->indicator(1) . $f->indicator(2),
              map { "\$$_->[0] $_->[1]" } $f->subfields;
        }
    }
    return join "\n", @w;
}

# Pola o danym tagu z MARCXML: [ { tag, ind1, ind2, podpola => [ { code, tekst } ] } ]
sub pola_z_xml ( $xml, $tag ) {
    return () unless defined $xml && length $xml;
    my $rec = eval { MARC::Record->new_from_xml( $xml, 'UTF-8' ) } or return ();
    return map {
        +{
            tag     => $_->tag,
            ind1    => $_->indicator(1),
            ind2    => $_->indicator(2),
            podpola => [ map { +{ code => $_->[0], tekst => $_->[1] } } $_->subfields ],
        }
    } grep { !$_->is_control_field } $rec->field($tag);
}

# Wiersze z danym tagiem
sub pola ( $tekst, $tag ) {
    return grep { substr( $_, 0, 3 ) eq $tag } split /\n/, $tekst;
}

1;
