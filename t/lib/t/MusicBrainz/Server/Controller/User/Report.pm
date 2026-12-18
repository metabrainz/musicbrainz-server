package t::MusicBrainz::Server::Controller::User::Report;
use strict;
use warnings;
use utf8;

use Test::Routine;
use Test::More;

with 't::Mechanize', 't::Context';

test 'Existing restrictions are shown next to the report option' => sub {
    my $test = shift;
    my $mech = $test->mech;
    my $c    = $test->c;

    MusicBrainz::Server::Test->prepare_test_database($c, '+editor');

    $mech->get('/login');
    $mech->submit_form(
        with_fields => { username => 'kuno', password => 'byld' },
    );

    $mech->get_ok('/user/Alice', 'Fetched profile of unrestricted user');
    $mech->content_lacks(
        'restrictions-info',
        'No restriction icon on profile if no restrictions apply',
    );

    $mech->get_ok('/user/Alice/report', 'Fetched report page');
    $mech->text_lacks(
        'This user already has',
        'No restriction note on report page if no restrictions apply',
    );

    note('We remove the editor’s edit note privileges and set Untrusted');
    $c->sql->do(<<~'SQL');
        UPDATE editor
           SET privs = 4+2048
         WHERE name = 'Alice'
        SQL

    my $single_restriction = 'This user already has the following ' .
        'restriction applied: Edit notes disabled.';

    $mech->get_ok('/user/Alice', 'Fetched profile of restricted user');
    $mech->content_contains(
        qq(title="$single_restriction"),
        'Restriction icon on profile lists the restriction (not Untrusted)',
    );

    $mech->get_ok('/user/Alice/report', 'Fetched report page');
    $mech->text_contains(
        $single_restriction,
        'Report page lists the restriction (but not Untrusted)',
    );

    note('We make kuno an account admin, who can also see Untrusted');
    $c->sql->do(<<~'SQL');
        UPDATE editor
           SET privs = 128
         WHERE name = 'kuno'
        SQL

    $mech->get('/logout');
    $mech->get('/login');
    $mech->submit_form(
        with_fields => { username => 'kuno', password => 'byld' },
    );

    my $two_restrictions = 'This user already has the following ' .
        'restrictions applied: Edit notes disabled and Untrusted.';

    $mech->get_ok('/user/Alice', 'Fetched profile as admin');
    $mech->content_contains(
        qq(title="$two_restrictions"),
        'Restriction icon on profile includes Untrusted for admins',
    );

    $mech->get_ok('/user/Alice/report', 'Fetched report page as admin');
    $mech->text_contains(
        $two_restrictions,
        'Report page includes Untrusted for admins, using the plural',
    );
};

1;
