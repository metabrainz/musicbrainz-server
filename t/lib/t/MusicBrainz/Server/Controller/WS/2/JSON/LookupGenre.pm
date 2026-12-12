package t::MusicBrainz::Server::Controller::WS::2::JSON::LookupGenre;
use utf8;
use strict;
use warnings;

use JSON;
use Test::Routine;
use Test::More;
use MusicBrainz::Server::Test ws_test_json => {
    version => 2,
};

with 't::Mechanize', 't::Context';

test 'basic genre lookup' => sub {

    MusicBrainz::Server::Test->prepare_test_database(shift->c, '+webservice');

    ws_test_json 'basic genre lookup',
    '/genre/51cfaac4-6696-480b-8f1b-27cfc789109c' => {
        id => '51cfaac4-6696-480b-8f1b-27cfc789109c',
        name => 'grime',
        disambiguation => 'stuff',
    };
};

test 'genre lookup with aliases and annotation' => sub {

    my $test = shift;
    MusicBrainz::Server::Test->prepare_test_database($test->c, '+webservice');
    MusicBrainz::Server::Test->prepare_test_database(
        $test->c,
        '+webservice_annotation',
    );

    ws_test_json 'genre lookup, inc=aliases+annotation',
    '/genre/51cfaac4-6696-480b-8f1b-27cfc789109c?inc=aliases+annotation' => {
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
    };
};

test 'genre lookup with URL relationships' => sub {

    MusicBrainz::Server::Test->prepare_test_database(shift->c, '+webservice');

    ws_test_json 'genre lookup, inc=url-rels',
    '/genre/51cfaac4-6696-480b-8f1b-27cfc789109c?inc=url-rels' => {
        id => '51cfaac4-6696-480b-8f1b-27cfc789109c',
        name => 'grime',
        disambiguation => 'stuff',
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
    };
};

1;
