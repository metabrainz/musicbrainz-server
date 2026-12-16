package t::MusicBrainz::Server::Controller::WS::js::CoverArtUpload;
use strict;
use warnings;

use Test::More;
use Test::Routine;
use Test::JSON import => [ 'is_json' ];

with 't::Mechanize', 't::Context';

use HTTP::Request::Common qw( POST );
use HTTP::Status qw( :constants );
use JSON;
use MusicBrainz::Server::Constants qw( $EDIT_RELEASE_ADD_COVER_ART );
use MusicBrainz::Server::Test ws_test => {
    version => 'js',
};
use t::Util::BeginnerLimits qw( make_beginner wrap_beginner_limits );

test 'jpg post fields' => sub {
    my $test = shift;
    my $mech = $test->mech;
    my $c = $test->c;

    MusicBrainz::Server::Test->prepare_test_database($c);

    # Insert a fake piece of cover art for the release so that we don't
    # have to perform a bucket ownership check in
    # /ws/js/cover-art-upload, which requires external HTTP requests.
    $c->sql->do(<<~'SQL');
        INSERT INTO edit (id, editor, type, status, expire_time)
            VALUES (1, 1, 314, 2, '2000-01-01');

        INSERT INTO cover_art_archive.cover_art (id, release, edit, ordering, date_uploaded, mime_type)
            VALUES (1, 2, 1, 1, now(), 'image/jpeg');
        SQL

    $mech->get_ok('/login');
    $mech->submit_form( with_fields => { username => 'new_editor', password => 'password' } );

    $mech->default_header('Accept' => 'application/json');
    $mech->get_ok('/ws/js/cover-art-upload/f205627f-b70a-409d-adbe-66289b614e80?mime_type=image/jpeg',
                  'cover art upload signature request');

    my $decoded = from_json($mech->content);

    ok($decoded->{image_id} > 4250923260, 'image_id is a large integer');
    is($decoded->{formdata}->{'x-archive-meta-collection'}, 'coverartarchive');
    is($decoded->{formdata}->{'x-archive-auto-make-bucket'}, '1');
    is($decoded->{formdata}->{'x-archive-meta-mediatype'}, 'image');
    is($decoded->{formdata}->{'key'},
        'mbid-f205627f-b70a-409d-adbe-66289b614e80-'.$decoded->{image_id}.'.jpg');
    is($decoded->{formdata}->{'acl'}, 'public-read');
    is($decoded->{formdata}->{'content-type'}, 'image/jpeg');
};

test 'Beginners are limited in how much cover art they can add per day' => sub {
    my $test = shift;
    my $mech = $test->mech;
    my $c = $test->c;

    MusicBrainz::Server::Test->prepare_test_database($c);
    make_beginner($c, 1);

    $c->sql->do(<<~"SQL");
        INSERT INTO edit (editor, type, status, expire_time)
            VALUES (1, $EDIT_RELEASE_ADD_COVER_ART, 2, '2000-01-01');

        INSERT INTO cover_art_archive.cover_art (id, release, edit, ordering, date_uploaded, mime_type)
            VALUES (1, 2, currval('edit_id_seq'), 1, now(), 'image/jpeg');
        SQL

    my $wrapped_limits = wrap_beginner_limits(BEGINNER_DAILY_COVER_ART_ADD_LIMIT => 3);

    my $release_gid = 'f205627f-b70a-409d-adbe-66289b614e80';
    my $add_cover_art_url = "/release/$release_gid/add-cover-art";

    $mech->get_ok('/login');
    $mech->submit_form( with_fields => { username => 'new_editor', password => 'password' } );
    $mech->default_header('Accept' => 'application/json');

    my $sign = sub {
        my ($remaining) = @_;
        $mech->get(
            "/ws/js/cover-art-upload/$release_gid?mime_type=image/jpeg",
            'MB-Remaining-Edits' => $remaining,
        );
        return ($mech->status, from_json($mech->content));
    };

    my $submit = sub {
        my ($postfields, $remaining) = @_;
        $mech->request(POST $add_cover_art_url,
            'MB-Remaining-Edits' => $remaining,
            Content => [
                'add-cover-art.id' => $postfields->{image_id},
                'add-cover-art.nonce' => $postfields->{nonce},
                'add-cover-art.position' => 1,
                'add-cover-art.mime_type' => 'image/jpeg',
            ],
        );
        return $mech->status;
    };

    $mech->get_ok($add_cover_art_url, 'add cover art page opens below the limit');

    my ($status, $error) = $sign->(3);
    is($status, HTTP_FORBIDDEN, 'a batch that would go over the limit is not signed');
    like($error->{error}{message}, qr/^As a <a href="https:\/\/wiki\.musicbrainz\.org\/Editor" target="_blank">beginner editor<\/a>, you are limited to 3 new cover art images added per day\. You can add new cover art in 24 hours\.$/, 'signing error explains the limit');

    my @postfields;
    for (1..3) {
        ($status, my $postfields) = $sign->(2);
        is($status, HTTP_OK, 'uploads in a batch that fits are signed');
        push @postfields, $postfields;
    }

    is($submit->($postfields[0], 2), HTTP_OK, 'first image of the batch is added');
    is($submit->($postfields[1], 1), HTTP_OK, 'second image of the batch is added');

    is($submit->($postfields[2], 1), HTTP_FORBIDDEN, 'an image past the limit is rejected');
    like(
        from_json($mech->content)->{field}{id}{errors}[0],
        qr/^As a <a href="https:\/\/wiki\.musicbrainz\.org\/Editor" target="_blank">beginner editor<\/a>, you are limited to 3 new cover art images added per day\. You can add new cover art in 24 hours\.$/,
        'submission error explains the limit',
    );

    $mech->get($add_cover_art_url);
    is($mech->status, HTTP_FORBIDDEN, 'add cover art page is blocked at the limit');
    $mech->content_contains('Cover art limit reached');

    ($status, $error) = $sign->(1);
    is($status, HTTP_FORBIDDEN, 'uploads are no longer signed at the limit');

    my $cover_art_add_count = $c->sql->select_single_value(
        'SELECT count(*) FROM edit WHERE editor = 1 AND type = ?',
        $EDIT_RELEASE_ADD_COVER_ART,
    );
    is($cover_art_add_count, 3, 'only three cover art adds were entered');

    undef $wrapped_limits;
};

1;
