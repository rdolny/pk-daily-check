package DBNApp::Controller::Statystyka;
use Mojo::Base 'Mojolicious::Controller', -signatures;
use POSIX qw( strftime );

sub pokaz ($c) {
    my $model = $c->statystyka;
    my $typ   = ( $c->param('typ') // '' ) =~ /^([ab])$/ ? $1 : '';
    my $dzien = qr/^\d{4}-\d\d-\d\d$/;
    my $do    = ( $c->param('do') // '' ) =~ $dzien ? $c->param('do') : $c->dzis;
    my $od    = ( $c->param('od') // '' ) =~ $dzien ? $c->param('od') : ( $model->pierwszy_dzien // $do );
    ( $od, $do ) = ( $do, $od ) if $od gt $do;

    # Filtry wpisów; twórca jak w liście: LIKE, % zastępuje dowolny ciąg
    my $tworca = $c->param('tworca') // '';
    my $info   = $c->param('info')   // '';
    s/^\s+|\s+$//g for $tworca, $info;
    my $f = { typ => $typ, tworca => $tworca, info => $info };

    # Okres węższy niż całe dane: zestawienia stanu dotyczą wpisów dodanych w
    # okresie; wykres, zamknięte w okresie i operatorzy – wszystkich wpisów
    my $pierwszy = $model->pierwszy_dzien // $c->dzis;
    my $caly     = $od le $pierwszy && $do ge $c->dzis;
    my $fd       = $caly ? $f : { %$f, dodane_od => $od, dodane_do => $do };

    my $operatorzy = $model->operatorzy( $f, $od, $do );
    my $nazwy      = $c->koha->nazwy( map { $_->{lockbor} } @$operatorzy );
    $_->{nazwa} = $nazwy->{ $_->{lockbor} } // "czytelnik $_->{lockbor}" for @$operatorzy;

    # To samo imię i nazwisko na kilku kontach: dopisany numer czytelnika
    my %ile;
    $ile{ $_->{nazwa} }++ for @$operatorzy;
    $_->{nazwa} .= " (nr $_->{lockbor})" for grep { $ile{ $_->{nazwa} } > 1 } @$operatorzy;

    my $zgloszenia = $c->zgloszenia;
    $c->render(
        template     => 'statystyka/pokaz',
        stany        => $zgloszenia->stany,
        liczniki     => $zgloszenia->liczniki( $c->operator ),
        typ          => $typ,
        tworca       => $tworca,
        info         => $info,
        typy_bledow  => $zgloszenia->typy_bledow,
        wszyscy_tworcy => $model->tworcy($typ),
        od           => $od,
        caly         => $caly,
        do           => $do,
        kolumny      => \@DBNApp::Model::Statystyka::STANY,
        podsumowanie => $model->podsumowanie( $fd, $od, $do ),
        stan_bledow  => $model->stan_wg_bledu($fd),
        tworcy       => $model->tworcy($fd),
        przeplyw     => $model->przeplyw( $f, $od, $do ),
        operatorzy   => $operatorzy,
        duplikaty    => $model->duplikaty($fd),
    );
}

1;
