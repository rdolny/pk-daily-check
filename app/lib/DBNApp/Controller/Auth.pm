package DBNApp::Controller::Auth;
use Mojo::Base 'Mojolicious::Controller', -signatures;

sub formularz ($c) {
    return $c->redirect_to('/') if $c->session('bor');
    $c->render( template => 'auth/login', blad => undef );
}

sub zaloguj ($c) {
    return $c->render( template => 'auth/login', blad => 'Sesja wygasła, spróbuj ponownie.', status => 403 )
      if $c->validation->csrf_protect->has_error('csrf_token');

    my $u = $c->koha->zaloguj( $c->param('login'), $c->param('haslo') );
    unless ($u) {
        $c->app->log->info( 'Nieudane logowanie: ' . ( $c->param('login') // '' ) );
        return $c->render( template => 'auth/login', blad => 'Nieprawidłowy login lub hasło.', status => 401 );
    }
    $c->session( bor => $u->{borrowernumber}, nazwa => $u->{nazwa} );
    $c->redirect_to('/');
}

sub wyloguj ($c) {
    $c->session( expires => 1 );
    $c->redirect_to('login');
}

1;
