package t::MusicBrainz::Server::Controller::WS::2::LookupGenre;
use utf8;
use strict;
use warnings;

use Test::Routine;
use Test::More;

with 't::Mechanize', 't::Context';

use MusicBrainz::Server::Test ws_test => {
    version => 2,
};

test all => sub {

my $test = shift;
my $c = $test->c;

MusicBrainz::Server::Test->prepare_test_database($c, '+webservice');
MusicBrainz::Server::Test->prepare_test_database($c, '+webservice_annotation');

ws_test 'basic genre lookup',
    '/genre/51cfaac4-6696-480b-8f1b-27cfc789109c' =>
    '<?xml version="1.0" encoding="UTF-8"?>
<metadata xmlns="http://musicbrainz.org/ns/mmd-2.0#">
    <genre id="51cfaac4-6696-480b-8f1b-27cfc789109c">
        <name>grime</name>
        <disambiguation>stuff</disambiguation>
    </genre>
</metadata>';

ws_test 'genre lookup, inc=aliases+annotation',
    '/genre/51cfaac4-6696-480b-8f1b-27cfc789109c?inc=aliases+annotation' =>
    '<?xml version="1.0" encoding="UTF-8"?>
<metadata xmlns="http://musicbrainz.org/ns/mmd-2.0#">
    <genre id="51cfaac4-6696-480b-8f1b-27cfc789109c">
        <name>grime</name>
        <disambiguation>stuff</disambiguation>
        <annotation>
            <text>this is a genre annotation</text>
        </annotation>
        <alias-list count="1">
            <alias locale="en" sort-name="dirt" type="Genre name" type-id="61e89fea-acce-3908-a590-d999dc627ac9">dirt</alias>
        </alias-list>
    </genre>
</metadata>';

ws_test 'genre lookup, inc=url-rels',
    '/genre/51cfaac4-6696-480b-8f1b-27cfc789109c?inc=url-rels' =>
    '<?xml version="1.0" encoding="UTF-8"?>
<metadata xmlns="http://musicbrainz.org/ns/mmd-2.0#">
    <genre id="51cfaac4-6696-480b-8f1b-27cfc789109c">
        <name>grime</name>
        <disambiguation>stuff</disambiguation>
        <relation-list target-type="url">
            <relation type="wikidata" type-id="11a13c3b-15cb-4c1c-accc-0417f7f2019b">
                <target id="2b398b9c-a784-46cc-b4b1-c8bb78c12e04">https://www.wikidata.org/wiki/Q1319219</target>
                <direction>forward</direction>
            </relation>
        </relation-list>
    </genre>
</metadata>';

};

1;
