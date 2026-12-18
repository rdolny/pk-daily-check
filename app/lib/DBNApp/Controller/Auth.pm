package DBNApp::Controller::Auth;
use Mojo::Base 'Mojolicious::Controller', -signatures;

# Strona logowania z ogólną statystyką (jak w starej aplikacji)
sub _strona ( $c, %a ) {
    my $s = $c->statystyka;
    $c->render(
        template     => 'auth/login',
        blad         => undef,
        kolumny      => \@DBNApp::Model::Statystyka::STANY,
        stan_bledow  => $s->stan_wg_bledu(''),
        tworcy_stany => $s->tworcy_stany(''),
        %a,
    );
}

sub formularz ($c) {
    return $c->redirect_to('/') if $c->session('bor');
    $c->_strona;
}

sub zaloguj ($c) {
    return $c->_strona( blad => 'Sesja wygasła, spróbuj ponownie.', status => 403 )
      if $c->validation->csrf_protect->has_error('csrf_token');

    my $u = $c->koha->zaloguj( $c->param('login'), $c->param('haslo') );
    unless ($u) {
        $c->app->log->info( sprintf 'Nieudane logowanie: %s z %s', $c->param('login') // '', $c->tx->remote_address // '?' );
        return $c->_strona( blad => 'Nieprawidłowy login lub hasło.', status => 401 );
    }
    $c->session( bor => $u->{borrowernumber}, nazwa => $u->{nazwa} );
    $c->app->log->info( sprintf 'Logowanie: %s (bor %s) z %s', $u->{nazwa}, $u->{borrowernumber}, $c->tx->remote_address // '?' );
    $c->redirect_to('/');
}

sub wyloguj ($c) {
    $c->session( expires => 1 );
    $c->redirect_to('login');
}

1;
