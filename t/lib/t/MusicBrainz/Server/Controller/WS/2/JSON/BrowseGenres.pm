package t::MusicBrainz::Server::Controller::WS::2::JSON::BrowseGenres;
use utf8;
use strict;
use warnings;

use JSON;
use Test::Routine;
use MusicBrainz::Server::Test ws_test_json => {
    version => 2,
};
use MusicBrainz::Server::Test::WS qw(
    ws2_test_json_forbidden
    ws2_test_json_unauthorized
);

with 't::Mechanize', 't::Context';

test 'browse genres via collection, with includes' => sub {

    my $test = shift;
    MusicBrainz::Server::Test->prepare_test_database($test->c, '+webservice');
    MusicBrainz::Server::Test->prepare_test_database(
        $test->c,
        '+webservice_annotation',
    );

    ws_test_json 'browse genres via public collection, inc=aliases+annotation+url-rels',
    '/genre?collection=7749c811-d77c-4ea5-9a9e-e2a4e7ae0d1a&inc=aliases+annotation+url-rels' =>
        {
            'genre-offset' => 0,
            'genre-count' => 1,
            genres => [
                {
                    id => '51cfaac4-6696-480b-8f1b-27cfc789109c',
                    name => 'grime',
                    disambiguation => 'stuff',
                    annotation => 'this is a genre annotation',
                    aliases => [
                        {
                            begin => JSON::null,
                            end => JSON::null,
                            ended => JSON::false,
                            locale => 'en',
                            name => 'dirt',
                            primary => JSON::false,
                            'sort-name' => 'dirt',
                            type => 'Genre name',
                            'type-id' => '61e89fea-acce-3908-a590-d999dc627ac9',
                        },
                    ],
                    relations => [
                        {
                            attributes => [],
                            'attribute-values' => {},
                            'attribute-ids' => {},
                            begin => JSON::null,
                            end => JSON::null,
                            ended => JSON::false,
                            direction => 'forward',
                            'source-credit' => '',
                            'target-credit' => '',
                            'target-type' => 'url',
                            type => 'wikidata',
                            'type-id' => '11a13c3b-15cb-4c1c-accc-0417f7f2019b',
                            url => {
                                id => '2b398b9c-a784-46cc-b4b1-c8bb78c12e04',
                                resource => 'https://www.wikidata.org/wiki/Q1319219',
                            },
                        },
                    ],
                }],
        };
};

test 'browse genres via collection' => sub {

    MusicBrainz::Server::Test->prepare_test_database(shift->c, '+webservice');

    ws_test_json 'browse genres via public collection',
    '/genre?collection=7749c811-d77c-4ea5-9a9e-e2a4e7ae0d1a' =>
        {
            'genre-offset' => 0,
            'genre-count' => 1,
            genres => [
                {
                    id => '51cfaac4-6696-480b-8f1b-27cfc789109c',
                    name => 'grime',
                    disambiguation => 'stuff',
                }],
        };

    ws_test_json 'browse genres via private collection',
    '/genre?collection=7749c811-d77c-4ea5-9a9e-e2a4e7ae0d1b' =>
        {
            'genre-offset' => 0,
            'genre-count' => 1,
            genres => [
                {
                    id => '51cfaac4-6696-480b-8f1b-27cfc789109c',
                    name => 'grime',
                    disambiguation => 'stuff',
                }],
        },
    { username => 'the-anti-kuno', password => 'notreally' };


    ws2_test_json_forbidden 'browse genres via private collection, no credentials',
    '/genre?collection=7749c811-d77c-4ea5-9a9e-e2a4e7ae0d1b';

    ws2_test_json_unauthorized 'browse genres via private collection, bad credentials',
    '/genre?collection=7749c811-d77c-4ea5-9a9e-e2a4e7ae0d1b',
    { username => 'the-anti-kuno', password => 'idk' };

};

1;
