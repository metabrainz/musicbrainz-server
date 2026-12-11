package t::MusicBrainz::Server::Controller::BeginnerEditLimit;
use utf8;
use strict;
use warnings;

use HTTP::Request::Common qw( POST );
use HTTP::Status qw( :constants );
use JSON;
use MusicBrainz::Server::Constants qw(
    $BEGINNER_FLAG
    $EDIT_RELEASEGROUP_CREATE
);
use Test::More;
use Test::Routine;
use t::Util::BeginnerLimits qw( make_beginner wrap_beginner_limits );

with 't::Mechanize', 't::Context';

sub prepare {
    my ($c, $mech, $limit) = @_;

    MusicBrainz::Server::Test->prepare_test_database($c);
    make_beginner($c, 1);
    $c->sql->do(<<~"SQL");
        INSERT INTO edit (editor, type, status, open_time, expire_time)
        VALUES (1, $EDIT_RELEASEGROUP_CREATE, 2, now() - interval '11 hours 26 minutes', now()),
               (1, $EDIT_RELEASEGROUP_CREATE, 2, now() - interval '1 hour', now()),
               (1, $EDIT_RELEASEGROUP_CREATE, 2, now() - interval '25 hours', now());
        SQL

    $mech->get_ok('/login');
    $mech->submit_form( with_fields => { username => 'new_editor', password => 'password' } );

    return wrap_beginner_limits(BEGINNER_DAILY_EDIT_LIMIT => $limit);
}

sub add_release_groups {
    my ($mech, $count, $remaining) = @_;

    my $request = POST '/ws/js/edit/create',
        'Content-Type' => 'application/json',
        (defined $remaining ? ('MB-Remaining-Edits' => $remaining) : ()),
        Content => encode_json({
            edits => [map { {
                edit_type => $EDIT_RELEASEGROUP_CREATE,
                name => "Limit test $_",
                artist_credit => {
                    names => [{
                        artist => { id => 3, name => 'Bar' },
                        name => 'Bar',
                        join_phrase => '',
                    }],
                },
            } } 1..$count],
        });
    $mech->request($request);
    return $mech->status;
}

sub recent_edit_count {
    my ($c) = @_;

    return $c->sql->select_single_value(
        q{SELECT count(*) FROM edit WHERE editor = 1 AND open_time > now() - interval '24 hours'},
    );
}

test 'Beginners are limited in how many edits they can enter per day' => sub {
    my $test = shift;
    my ($c, $mech) = ($test->c, $test->mech);

    my $wrapped_limits = prepare($c, $mech, 3);

    $mech->get_ok('/release-group/create', 'edit pages open below the limit');

    is(add_release_groups($mech, 1, 2), HTTP_FORBIDDEN, 'a submission that would go over the limit is refused');
    is(from_json($mech->content)->{error}{errorCode}, 3, 'error has the beginner limit code');
    like(from_json($mech->content)->{error}{message}, qr/^As a <a href="https:\/\/wiki\.musicbrainz\.org\/Editor" target="_blank">beginner editor<\/a>, you are limited to 3 edits entered per day\. You can enter new edits in 12 hours and 34 minutes\.$/, 'error explains the limit');

    is(add_release_groups($mech, 1), HTTP_OK, 'an edit is entered up to the limit');

    $mech->get('/release-group/create');
    is($mech->status, HTTP_FORBIDDEN, 'edit pages are blocked at the limit');
    $mech->content_contains('Edit limit reached');
    $mech->content_contains(
        'As a <a href="https://wiki.musicbrainz.org/Editor" target="_blank">beginner editor</a>, you are limited to 3 edits entered per day. You can enter new edits in 12 hours and 34 minutes.',
    );

    $mech->get('/dialog?path=%2Frelease_group%2Fcreate');
    is($mech->status, HTTP_FORBIDDEN, 'dialogs are blocked at the limit');

    is(add_release_groups($mech, 1), HTTP_FORBIDDEN, 'edits are refused at the limit');

    $mech->request(POST '/release-group/create', [
        'edit-release-group.name' => 'Limit test',
        'edit-release-group.artist_credit.names.0.name' => 'Bar',
        'edit-release-group.artist_credit.names.0.artist.name' => 'Bar',
        'edit-release-group.artist_credit.names.0.artist.id' => '3',
    ]);
    is($mech->status, HTTP_FORBIDDEN, 'form submissions are refused');
    $mech->content_contains('Edit limit reached');

    is(recent_edit_count($c), 3, 'only the allowed edits were entered');

    $mech->get_ok('/logout');
    $c->sql->do('UPDATE editor SET privs = privs & ~?::integer WHERE id = 1', $BEGINNER_FLAG);
    $mech->get_ok('/login');
    $mech->submit_form( with_fields => { username => 'new_editor', password => 'password' } );
    $mech->get_ok('/release-group/create', 'non-beginners are not limited');
    is(add_release_groups($mech, 1), HTTP_OK, 'non-beginners can keep entering edits');

    undef $wrapped_limits;
};

test 'Multi-request submissions that fit are not cut off' => sub {
    my $test = shift;
    my ($c, $mech) = ($test->c, $test->mech);

    my $wrapped_limits = prepare($c, $mech, 5);

    is(add_release_groups($mech, 4), HTTP_FORBIDDEN, 'a request with too many edits is refused');
    is(recent_edit_count($c), 2, 'none of its edits were entered');

    is(add_release_groups($mech, 1, 4), HTTP_FORBIDDEN, 'a submission with too many remaining edits is refused');

    is(add_release_groups($mech, 1, 3), HTTP_OK, 'first request of a submission that fits');
    is(add_release_groups($mech, 1, 2), HTTP_OK, 'second request');
    is(add_release_groups($mech, 1, 1), HTTP_OK, 'last request reaches the limit');
    is(recent_edit_count($c), 5, 'the whole submission was entered');

    is(add_release_groups($mech, 1), HTTP_FORBIDDEN, 'further edits are refused');

    undef $wrapped_limits;
};

1;
