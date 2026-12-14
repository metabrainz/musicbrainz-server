package t::MusicBrainz::Server::Controller::WS::2::Search;
use strict;
use warnings;

use HTTP::Status qw( :constants );
use JSON::XS qw( decode_json );
use LWP::UserAgent::Mockable;
use Test::More;
use Test::Routine;

use DBDefs;

with 't::Mechanize', 't::Context';

test 'MBS-14455: WS/2 search is filtered on depth' => sub {
    my $test = shift;
    my $mech = $test->mech;

    no warnings 'redefine';
    local *DBDefs::MAX_SEARCH_RESULTS = sub { 500 };

    # limit 25 + offset 476 = depth 501 > 500
    $mech->get('/ws/2/artist?query=Duo&limit=25&offset=476');
    is($mech->status, HTTP_BAD_REQUEST, 'Deep WS/2 search gives a bad request error');
    $mech->content_contains('Must retrieve at most 500 search results, not 501.',
        'Deep WS/2 search gives an explanatory message.');

    LWP::UserAgent::Mockable->set_record_pre_callback(sub {
        my $response = HTTP::Response->new;
        $response->code(HTTP_OK);
        $response->content(<<~'EOF');
            {
              "offset": 0,
              "count": 1755,
              "artists": [
                {
                  "id": "3931e712-b43a-4271-b8e6-dd70a74c1d57",
                  "type": "Group",
                  "type-id": "e431f5f6-b5d2-343d-8b36-72607fffb74b",
                  "score": 87,
                  "name": "Duo",
                  "sort-name": "Duo",
                  "life-span": {
                    "ended": null
                  }
                }
              ]
            }
            EOF
        return $response;
    });

    # limit 25 + offset 475 = 500
    $mech->get_ok('/ws/2/artist?query=Duo&limit=25&offset=475',
                  'Maxed out WS/2 search still works');

    # limit 25 + offset 0 = 25 < 500
    $mech->get_ok('/ws/2/artist?query=Duo&limit=25&offset=0&fmt=json',
                  'First page of WS/2 search still works');
    is(decode_json($mech->content)->{count}, 1755,
        'First page of WS/2 search still counts uncapped total hits');

    LWP::UserAgent::Mockable->finished;
};

test 'MBS-14470: WS/2 search sets X-MB-* headers alongside X-Accel-Redirect' => sub {
    my $test = shift;
    my $mech = $test->mech;

    no warnings 'redefine';
    local *DBDefs::SEARCH_X_ACCEL_REDIRECT = sub { 1 };
    local *DBDefs::SEARCH_SERVER = sub { 'search.example:8983/solr' };

    $mech->default_header('Accept' => 'application/xml');
    $mech->get('/ws/2/artist?query=love');

    is($mech->status, HTTP_OK, 'search request succeeds');
    ok(defined $mech->res->header('X-Accel-Redirect'),
        'response carries X-Accel-Redirect');
    is($mech->res->header('X-MB-Version'),
        DBDefs->GIT_SHA . '@' . DBDefs->GIT_BRANCH,
        'response carries X-MB-Version');
    is($mech->res->header('X-MB-Endpoint'), '/ws/2',
        'response carries X-MB-Endpoint: /ws/2');
    ok(defined $mech->res->header('X-MB-Container'),
        'response carries X-MB-Container');
};

test 'MBS-13099: WS/2 search for genres' => sub {
    my $test = shift;
    my $mech = $test->mech;

    my $requested_url;
    LWP::UserAgent::Mockable->set_record_pre_callback(sub {
        my ($request) = @_;
        $requested_url = $request->uri->as_string;
        my $response = HTTP::Response->new;
        $response->code(HTTP_OK);
        $response->content(<<~'EOF');
            {
              "offset": 0,
              "count": 1,
              "genres": [
                {
                  "id": "1b50083b-1afa-4778-82c8-548b309af783",
                  "score": 100,
                  "name": "dubstep"
                }
              ]
            }
            EOF
        return $response;
    });

    $mech->get_ok('/ws/2/genre?query=dubstep&fmt=json', 'Genre search works');
    like($requested_url, qr{/genre/}, 'Genre search queries the genre core');
    is(decode_json($mech->content)->{genres}[0]{name}, 'dubstep',
        'Genre search returns the response of the search server');

    LWP::UserAgent::Mockable->finished;

    $mech->get('/ws/2/genre/all?limit=1&fmt=json');
    is($mech->status, HTTP_OK, 'The genre list still works');
};

1;
