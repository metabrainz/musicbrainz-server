package MusicBrainz::Server::Controller::WS::js;

use Moose;
use MooseX::MethodAttributes;

extends 'MusicBrainz::Server::ControllerBase::WS::js';

use utf8;
use Data::OptList;
use DBDefs;
use English;
use HTTP::Request;
use HTTP::Status qw( :constants );
use Digest::MD5 qw( md5_hex );
use IO::Compress::Gzip qw( gzip $GzipError );
use JSON qw( encode_json decode_json );
use List::AllUtils qw( max part uniq_by );
use LWP::UserAgent;
use MusicBrainz::Errors qw(
    build_request_and_user_context
    capture_exceptions
    send_message_to_sentry
);
use MusicBrainz::Server::WebService::Validator;
use MusicBrainz::Server::Entity::Util::JSON qw( to_json_array );
use MusicBrainz::Server::Filters;
use MusicBrainz::Server::Data::Search qw( escape_query );
use MusicBrainz::Server::Data::Utils qw( generate_token type_to_model );
use MusicBrainz::Server::Constants qw(
    entities_with
    %ENTITIES
    $CONTACT_URL
    $ADDING_NOTES_DISABLED_FLAG
    $EDITING_DISABLED_FLAG
    $EDIT_EVENT_ADD_EVENT_ART
    $EDIT_RELEASE_ADD_COVER_ART
    $SPAMMER_FLAG
    $VOTING_DISABLED_FLAG
);
use MusicBrainz::Server::ControllerUtils::BeginnerLimits qw(
    beginner_limit_error
    remaining_edits
);
use MusicBrainz::Server::ControllerUtils::JSON qw( serialize_pager );
use MusicBrainz::Server::Translation qw( l );
use MusicBrainz::Server::Validation qw(
    is_database_row_id
    is_guid
    is_positive_integer
);
use Readonly;
use Scalar::Util qw( blessed );
use Text::Trim;
use Time::Piece;
use URI;
use XML::XPath;
use DateTime;

# This defines what options are acceptable for WS calls
my $ws_defs = Data::OptList::mkopt([
    'medium' => {
        method => 'GET',
        inc => [ qw(recordings rels) ],
        optional => [ qw(q artist tracks limit page timestamp) ],
    },
    'tracks' => {
        method => 'GET',
        optional => [ qw(q page ) ],
    },
    'cdstub' => {
        method => 'GET',
        optional => [ qw(q artist tracks limit page timestamp) ],
    },
    'check-login' => {
        method => 'GET',
    },
    'cover-art-upload' => {
        method => 'GET',
    },
    'event-art-upload' => {
        method => 'GET',
    },
    'entity' => {
        method => 'GET',
        inc => [ qw(rels) ],
    },
    'entities' => {
        method => 'GET',
    },
    'events' => {
        method => 'GET',
    },
    'type-info' => {
        method => 'GET',
    },
    'find-possible-spammers' => {
        method => 'GET',
    },
    'mark-spammer' => {
        method => 'GET',
    },
]);

with 'MusicBrainz::Server::WebService::Validator' =>
{
     defs => $ws_defs,
     version => 'js',
};

sub medium : Chained('root') PathPart Args(1) {
    my ($self, $c, $id) = @_;

    my $medium = $c->model('Medium')->get_by_id($id);

    unless ($medium) {
        $c->stash->{error} = 'No medium found with this ID.';
        $c->detach('bad_req');
    }

    $c->model('MediumFormat')->load($medium);
    $c->model('MediumCDTOC')->load_for_mediums($medium);
    $c->model('CDTOC')->load($medium->all_cdtocs);
    $c->model('Track')->load_for_mediums($medium);
    $c->model('ArtistCredit')->load($medium->all_tracks);
    $c->model('Artist')->load(map { @{ $_->artist_credit->names } }
                              $medium->all_tracks);

    if ($c->stash->{inc}->recordings) {
        $c->model('Recording')->load($medium->all_tracks);
        $c->model('ArtistCredit')->load(map { $_->recording } $medium->all_tracks);

        if ($c->stash->{inc}->rels) {
            $c->model('Relationship')->load_cardinal(map { $_->recording } $medium->all_tracks);
        }
    }

    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json($medium->TO_JSON));
}

sub tracks : Chained('root') PathPart Args(1) {
    my ($self, $c, $medium_id) = @_;

    $self->detach_with_error($c, "malformed medium id: $medium_id", HTTP_BAD_REQUEST)
        unless is_database_row_id($medium_id);

    my $page = $c->stash->{args}{page} || 1;
    $self->detach_with_error($c, "malformed page: $page", HTTP_BAD_REQUEST)
        unless is_positive_integer($page);

    my ($pager, $tracks) = $c->model('Track')->load_for_medium_paged($medium_id, $page);
    $c->model('Track')->load_related_info($c->user_exists ? $c->user->id : undef, @$tracks);

    my $tracks_json_array = to_json_array($tracks);
    my $linked_entities = $MusicBrainz::Server::Entity::Util::JSON::linked_entities;

    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json({
        linked_entities => {
            link_attribute_type => ($linked_entities->{link_attribute_type} // {}),
            link_type => ($linked_entities->{link_type} // {}),
        },
        pager => serialize_pager($pager),
        tracks => $tracks_json_array,
    }));
}

sub cdstub : Chained('root') PathPart Args(1) {
    my ($self, $c, $id) = @_;

    my $cdstub = $c->model('CDStub')->get_by_discid($id);
    my $ret = {
        toc => '',
        tracks => [],
    };

    if ($cdstub)
    {
        $c->model('CDStubTrack')->load_for_cdstub($cdstub);
        $cdstub->update_track_lengths;

        $ret->{toc} = $cdstub->toc;
        $ret->{tracks} = [ map {
            {
                name => $_->title,
                artist => $_->artist,
                length => $_->length,
                artist => $_->artist,
            }
        } $cdstub->all_tracks ];
    }

    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json($ret));
}

sub tracklist_results {
    my ($self, $c, $results) = @_;

    my @output;

    my @gids = map { $_->entity->gid } @$results;

    my @releases = values %{ $c->model('Release')->get_by_gids(@gids) };
    $c->model('Medium')->load_for_releases(@releases);
    $c->model('MediumFormat')->load(map { $_->all_mediums } @releases);
    $c->model('ArtistCredit')->load(@releases);

    for my $release ( @releases )
    {
        next unless $release;

        for my $medium ($release->all_mediums)
        {
            push @output, {
                gid => $release->gid,
                name => $release->name,
                position => $medium->position,
                format => $medium->format ? $medium->format->TO_JSON : undef,
                medium => $medium->name,
                comment => $release->comment,
                artist => $release->artist_credit->name,
                medium_id => $medium->id,
            };
        }
    }

    return uniq_by { $_->{medium_id} } @output;
}

sub disc_results {
    my ($self, $type, $results) = @_;

    my @output;
    for (@$results)
    {
        my %result = (
            discid => $_->entity->discid,
            name => $_->entity->title,
            artist => $_->entity->artist,
        );

        $result{comment} = $_->entity->comment if $type eq 'cdstub';
        $result{barcode} = $_->entity->barcode->format if $type eq 'cdstub';

        push @output, \%result;
    }

    return @output;
}

sub disc_search {
    my ($self, $c, $type) = @_;

    my $query = escape_query(trim $c->stash->{args}->{q});
    my $artist = escape_query($c->stash->{args}->{artist});
    my $tracks = escape_query($c->stash->{args}->{tracks});
    my $limit = $c->stash->{args}->{limit} || 10;
    my $page = $c->stash->{args}->{page} || 1;

    # FIXME Should be able to remove the 'OR' when Lucene 4.0 comes out
    my $title = $type eq 'release' ? "release:($query*) OR release:($query)" : "$query* OR $query";
    my @query;

    push @query, $title if $query;
    push @query, "artist:($artist)" if $artist;
    push @query, ($type eq 'release' ? "tracksmedium:($tracks)" : "tracks:($tracks)") if $tracks;

    $query = join(' AND ', @query);

    my $source_endpoint = $type eq 'release' ? '/ws/js/medium' : '/ws/js/cdstub';
    my $response = $c->model('Search')->external_search(
        $type, $query, $limit, $page, 1, source_endpoint => $source_endpoint);
    my @output;

    if ($response->{pager})
    {
        my $pager = $response->{pager};

        @output = $type eq 'release' ?
            $self->tracklist_results($c, $response->{results}) :
            $self->disc_results($type, $response->{results});

        push @output, {
            pages => $pager->last_page,
            current => $pager->current_page,
        };
    }
    else
    {
        # If an error occurred just ignore it for now and return an
        # empty list.  The javascript code for autocomplete doesn't
        # have any way to gracefully report or deal with
        # errors. --warp.
    }

    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json(\@output));
}

sub medium_search : Chained('root') PathPart('medium') Args(0) {
    my ($self, $c) = @_;

    return $self->disc_search($c, 'release');
}

sub cdstub_search : Chained('root') PathPart('cdstub') Args(0) {
    my ($self, $c) = @_;

    return $self->disc_search($c, 'cdstub');
}

sub _detach_with_ia_server_error {
    my ($self, $c, $error) = @_;

    $self->detach_with_error($c, {
        message => l(
            'An error occurred trying to communicate with the ' .
            'Internet Archive servers. Please wait a few moments ' .
            'and try again.',
        ),
        error_details => "$error",
    });
}

sub _detach_with_temporary_delay : Private {
    my ($self, $c) = @_;

    $self->detach_with_error($c, {
        message => l(
            'We’ve hit a temporary delay while trying to fetch metadata ' .
            'from the Internet Archive. Please wait a minute and try again.',
        ),
    }, HTTP_INTERNAL_SERVER_ERROR);
}

sub cover_art_upload : Chained('root') PathPart('cover-art-upload') Args(1)
{
    my ($self, $c, $gid) = @_;

    $self->_art_upload(
        $c,
        $gid,
        add_art_edit_type => $EDIT_RELEASE_ADD_COVER_ART,
        art_archive_model => $c->model('CoverArtArchive'),
        art_archive_owner => 'caa@musicbrainz.org',
        bad_owner_message => l(
            'Cover art can’t be uploaded to this release ' .
            'because we don’t own the associated item at ' .
            'the Internet Archive. Please contact us at ' .
            '{contact_url} so we can resolve this.',
            {contact_url => $CONTACT_URL},
        ),
    );
}

sub event_art_upload : Chained('root') PathPart('event-art-upload') Args(1)
{
    my ($self, $c, $gid) = @_;

    $self->_art_upload(
        $c,
        $gid,
        add_art_edit_type => $EDIT_EVENT_ADD_EVENT_ART,
        art_archive_model => $c->model('EventArtArchive'),
        art_archive_owner => 'eventartarchive@metabrainz.org',
        bad_owner_message => l(
            'Event art can’t be uploaded to this event ' .
            'because we don’t own the associated item at ' .
            'the Internet Archive. Please contact us at ' .
            '{contact_url} so we can resolve this.',
            {contact_url => $CONTACT_URL},
        ),
    );
}

sub _art_upload {
    my ($self, $c, $gid, %opts) = @_;

    $self->cookie_login_or_error($c, 'not logged in');

    if (my $limit_error = beginner_limit_error(
        $c,
        edit_types => [
            ($opts{add_art_edit_type}) x max(1, remaining_edits($c)),
        ],
    )) {
        $self->detach_with_error($c, { message => $limit_error }, HTTP_FORBIDDEN);
    }

    my $art_archive_model = $opts{art_archive_model};
    my $art_archive_owner = $opts{art_archive_owner};

    my $mime_type = $c->request->params->{mime_type};
    unless ($art_archive_model->is_valid_mime_type($mime_type)) {
        $self->detach_with_error($c, 'invalid mime_type');
    }

    my $archive = $art_archive_model->art_archive_name;
    my $bucket = 'mbid-' . $gid;

    # It's not currently possible for the IA to reserve the mbid-*
    # identifer space for the CAA account, so we're creating the bucket
    # before any edits can be submitted to ensure that we're the
    # owner. If it already exists, we ensure that we're the owner of
    # the existing bucket. Anomalies here should produce an error
    # informing the user to contact us; in that case we'll have to
    # contact the IA to transfer ownership and deal with any malicious
    # activity.

    my $context = $c->model('MB')->context;

    unless ($art_archive_model->exists_for_entity_gid($gid)) {
        my $bucket_uri = URI->new(DBDefs->INTERNET_ARCHIVE_UPLOAD_PREFIXER($bucket));
        $bucket_uri->scheme('https');

        my $is_development_environment = (
            (DBDefs->DEVELOPMENT_SERVER || DBDefs->DB_STAGING_TESTING_FEATURES) &&
            $bucket_uri->authority !~ m/\.archive\.org$/
        );
        if ($is_development_environment) {
            # This allows using contrib/ssssss.psgi for testing, but
            # we have two checks to make sure we're not leaking
            # credentials over HTTP in production.
            $bucket_uri->scheme('http');
        }

        my $s3_request = HTTP::Request->new(PUT => $bucket_uri->as_string);
        $s3_request->header(
            'authorization' => sprintf(
                'LOW %s:%s',
                $art_archive_model->art_archive_s3_access_key,
                $art_archive_model->art_archive_s3_secret_key,
            ),
        );
        $s3_request->header('x-archive-meta-collection' => "${archive}artarchive");
        $s3_request->header('x-archive-auto-make-bucket' => '1');
        $s3_request->header('x-archive-meta-mediatype' => 'image');
        $s3_request->header('x-archive-meta-noindex' => 'true');

        my $lwp = LWP::UserAgent->new;
        $lwp->env_proxy;
        $lwp->timeout(30);
        $lwp->agent(DBDefs->LWP_USER_AGENT);

        my $response = $lwp->request($s3_request);
        if ($response->is_success) {
            # The bucket was created succesfully.
        } elsif ($response->code == HTTP_CONFLICT) {
            my $s3_error_code;
            my $xp_error;

            capture_exceptions(sub {
                my $xp = XML::XPath->new(xml => $response->decoded_content);
                $s3_error_code = $xp->find('/Error/Code')->string_value;
            }, sub {
                $xp_error = shift;
            });

            if (!defined $s3_error_code || defined $xp_error) {
                $self->_detach_with_ia_server_error($c, $xp_error);
            }

            if ($s3_error_code eq 'BucketAlreadyExists') {
                # Check that we're the owner of the existing bucket.
                my $ia_metadata_uri = DBDefs->INTERNET_ARCHIVE_IA_METADATA_PREFIX . "/$bucket";
                $response = $lwp->request(HTTP::Request->new(GET => $ia_metadata_uri));

                my $item_metadata_content = $response->decoded_content;
                my $item_metadata;
                my $json_decode_error;

                if ($response->is_success) {
                    capture_exceptions(sub {
                        $item_metadata = $c->json->decode($item_metadata_content);
                    }, sub {
                        $json_decode_error = shift;
                    });
                } else {
                    $self->_detach_with_ia_server_error($c, $item_metadata_content);
                }

                if (
                    !defined $item_metadata ||
                    ref($item_metadata) ne 'HASH' ||
                    defined $json_decode_error
                ) {
                    $self->_detach_with_ia_server_error($c, $json_decode_error);
                }

                unless (%{$item_metadata}) {
                    # If the response is an empty object, we're waiting for
                    # the item to become registered in the metadata service.
                    $self->_detach_with_temporary_delay($c);
                }

                if ($item_metadata->{is_dark}) {
                    $self->detach_with_error(
                        $c,
                        {
                            message => l(
                                'The Internet Archive has had a takedown ' .
                                'request in the past for this item, so we ' .
                                'are unable to allow any more uploads.',
                            ),
                        },
                    );
                }

                my $uploader = $item_metadata->{metadata}{uploader};
                if (!defined $uploader) {
                    send_message_to_sentry(
                        "Undefined uploader for $archive art item at $ia_metadata_uri",
                        build_request_and_user_context($c),
                        extra => {
                            response_code => $response->code,
                            response_content => $item_metadata_content,
                        },
                    );
                    $self->_detach_with_ia_server_error(
                        $c,
                        'uploader is undef',
                    );
                }

                if (
                    (
                        !$is_development_environment &&
                        $uploader ne $art_archive_owner
                    ) || (
                        $is_development_environment &&
                        $uploader ne 'ssssss@musicbrainz.org'
                    )
                ) {
                    send_message_to_sentry(
                        "Bad uploader for $archive art item at $ia_metadata_uri",
                        build_request_and_user_context($c),
                        extra => {
                            response_code => $response->code,
                            response_content => $item_metadata_content,
                        },
                    );
                    $self->detach_with_error(
                        $c,
                        {
                            message => l(
                                'Images can’t be uploaded here because ' .
                                'we don’t own the associated item at ' .
                                'the Internet Archive. Please contact us ' .
                                'at {contact_url} so we can resolve this.',
                                {contact_url => $CONTACT_URL},
                            ),
                        },
                    );
                }
            }
        } else {
            send_message_to_sentry(
                "Error creating $archive art item bucket at " . $bucket_uri->as_string,
                build_request_and_user_context($c),
                extra => {
                    response_code => $response->code,
                    response_content => $response->decoded_content,
                },
            );
            $self->_detach_with_ia_server_error($c, $response->decoded_content);
        }
    }

    my $id = $c->request->params->{image_id} // $art_archive_model->fresh_id;

    if ($art_archive_model->is_id_in_use($id)) {
        $self->detach_with_error($c, {message => "The ID $id is already in use (1)."});
    }

    # Create a nonce associated with this image ID which we'll later
    # use to verify that the user went through this endpoint to
    # initiate the upload. This is necessary to ensure we're the owner
    # of the bucket (see above) before allowing any edit submission.
    my $nonce_key = "${archive}_art_upload_nonce:$id";
    my $existing_nonce = $context->store->get($nonce_key);
    if ($existing_nonce) {
        $self->detach_with_error($c, {message => "The ID $id is already in use (2)."});
    }
    my $nonce = generate_token();
    $context->store->set($nonce_key, $nonce);
    # Expire the nonce in 1 hour.
    $context->store->expire($nonce_key, 60 * 60);

    my %s3_policy;
    $s3_policy{mime_type} = $mime_type;
    my $expiration = gmtime() + 3600;
    $s3_policy{expiration} = $expiration->datetime . '.000Z';

    my $action = URI->new(DBDefs->INTERNET_ARCHIVE_UPLOAD_PREFIXER($bucket));
    # On test servers using contrib/ssssss.psgi, have the client send uploads
    # to `MusicBrainz::Server::Controller::SSSSSSProxy`.
    if (DBDefs->DB_STAGING_TESTING_FEATURES) {
        my $ssssss_server = URI->new(DBDefs->SSSSSS_SERVER);
        if ($action->authority eq $ssssss_server->authority) {
            $action->scheme($c->req->uri->scheme);
            $action->authority(DBDefs->WEB_SERVER);
            $action->path('/ssssss' . $action->path);
        }
    }

    my $data = {
        action => $action->as_string,
        image_id => "$id",
        formdata => $art_archive_model->post_fields($bucket, $gid, $id, \%s3_policy),
        nonce => $nonce,
    };

    $c->res->headers->header(
        'Cache-Control' => 'private, no-store',
        'Expires' => '0',
        'Pragma' => 'no-cache',
    );
    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json($data));
}

sub entity : Chained('root') PathPart('entity') Args(1)
{
    my ($self, $c, $gid) = @_;

    unless (is_guid($gid)) {
        $c->stash->{error} = "$gid is not a valid MusicBrainz ID.";
        $c->detach('bad_req');
        return;
    }

    my $entity;
    my $type;

    for (entities_with(['mbid'], take => 'model')) {
        $type = $_;
        $entity = $c->model($type)->get_by_gid($gid);
        last if defined $entity;
    }

    unless (defined $entity) {
        $c->stash->{error} = 'The requested entity was not found.';
        $c->detach('not_found');
        return;
    }

    my $data = $c->stash->{serializer}->serialize_internal($c, $entity);
    my $entity_properties = $ENTITIES{$type};
    if ($entity_properties->{mbid}{relatable}) {
        my $relationships = [map {$_->TO_JSON} $entity->all_relationships];
        $data->{relationships} = $relationships if @$relationships;
    }

    if ($type eq 'Event') {
        my %related_entities =
            $c->model('Event')->find_related_entities([$entity], 3);
        $data->{related_entities} = $related_entities{$entity->id};
    }

    if ($type eq 'Recording') {
        $c->model('ISRC')->load_for_recordings($entity);
        my $appears_on = $c->model('Recording')->appears_on([$entity], 3, 1);
        $data->{appearsOn} = $appears_on->{$entity->id};
    }

    if ($type eq 'Work') {
        my %artists = $c->model('Work')->find_artists([$entity], 3);
        $data->{related_artists} = $artists{$entity->id};
    }

    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json($data));
}

Readonly our $MAX_FETCHED_ENTITIES => 25;

Readonly our $MAX_FETCHED_ENTITIES_URL_LENGTH => (
    # 36 => Length of an MBID.
    # 24 => Number of separators.
    ($MAX_FETCHED_ENTITIES * 36) + ($MAX_FETCHED_ENTITIES - 1)
);

sub entities : Chained('root') PathPart('entities') Args(2)
{
    my ($self, $c, $type_name, $raw_ids) = @_;

    my $type_model_name = eval { type_to_model($type_name) };

    $self->detach_with_error($c, "unknown type: $type_name", HTTP_BAD_REQUEST)
        if $EVAL_ERROR;

    my $type_model = $c->model($type_model_name);

    # Limit to 25 MBIDs.
    my @input_values =
        split /\+/,
        (substr $raw_ids, 0, $MAX_FETCHED_ENTITIES_URL_LENGTH);

    if (scalar(@input_values) > $MAX_FETCHED_ENTITIES) {
        @input_values = @input_values[0 .. ($MAX_FETCHED_ENTITIES - 1)];
    }

    my ($ids, $gids, $invalid_ids) = part {
        is_database_row_id($_) ? 0 : (is_guid($_) ? 1 : 2)
    } @input_values;

    if (defined $invalid_ids && @$invalid_ids) {
        $self->detach_with_error(
            $c,
            'invalid ids: ' . (join q(, ), @$invalid_ids),
            HTTP_BAD_REQUEST,
        );
    }

    my @ids = defined $ids ? @$ids : ();
    my @gids = defined $gids ? @$gids : ();

    if (@ids && !$type_model->can('get_by_ids')) {
        $self->detach_with_error($c, "model does not support numeric ids: $type_name", HTTP_BAD_REQUEST);
    }

    if (@gids && !$type_model->can('get_by_gids')) {
        $self->detach_with_error($c, "model does not support gids: $type_name", HTTP_BAD_REQUEST);
    }

    my $results = {};
    my $serializer = $c->stash->{serializer};

    if (@ids) {
        my $id_obj_map = $type_model->get_by_ids(@ids);
        for my $id (@ids) {
            my $entity = $id_obj_map->{$id};
            if (defined $entity) {
                $results->{$id} = $entity;
            }
        }
    }

    if (@gids) {
        my $gid_obj_map = $type_model->get_by_gids(@gids);
        for my $gid (@gids) {
            my $entity = $gid_obj_map->{$gid};
            if (defined $entity) {
                $results->{$gid} = $entity;
            }
        }
    }

    my @entities = values %{$results};

    if ($ENTITIES{$type_name}{artist_credits}) {
        $c->model('ArtistCredit')->load(@entities);
    }

    if ($ENTITIES{$type_name}{aliases}) {
        $c->model(type_to_model($type_name))->load_aliases(@entities);
    }

    if ($ENTITIES{$type_name}{type}) {
        $c->model(type_to_model($type_name) . 'Type')->load(@entities);
    }

    if ($type_name eq 'area') {
        $c->model('Area')->load_containment(@entities);
    }

    my %related_entities;
    if ($type_name eq 'event') {
        %related_entities = $c->model('Event')->find_related_entities(\@entities, 3);
    }

    if ($type_name eq 'place') {
        $c->model('Area')->load(@entities);
        $c->model('Area')->load_containment(map { $_->area } @entities);
    }

    my $appears_on;
    if ($type_name eq 'recording') {
        $c->model('ISRC')->load_for_recordings(@entities);
        $appears_on = $c->model('Recording')->appears_on(\@entities, 3, 1);
    }

    if ($type_name eq 'release') {
        $c->model('Release')->load_release_events(@entities);
        $c->model('ReleaseLabel')->load(@entities);
        $c->model('Label')->load(map { $_->all_labels } @entities);
    }

    my %artists;
    if ($type_name eq 'work') {
        %artists = $c->model('Work')->find_artists(\@entities, 3);
        $c->model('Language')->load_for_works(@entities);
    }

    while (my ($id, $entity) = each %{$results}) {
        my $json_entity = $entity->TO_JSON;
        if ($type_name eq 'event') {
            $json_entity->{related_entities} = $related_entities{$entity->id};
        }
        if ($type_name eq 'recording') {
            $json_entity->{appearsOn} = $appears_on->{$entity->id};
        }
        if ($type_name eq 'work') {
            $json_entity->{related_artists} = $artists{$entity->id};
        }
        $results->{$id} = $json_entity;
    }

    $c->res->content_type($serializer->mime_type . '; charset=utf-8');
    $c->res->body(encode_json({
        results => $results,
    }));
}

sub default : Path
{
    my ($self, $c, $resource) = @_;

    $c->stash->{serializer} = $self->get_serialization($c);
    $c->stash->{error} = "Invalid resource: $resource";
    $c->detach('bad_req');
}

sub events : Chained('root') PathPart('events') {
    my ($self, $c) = @_;

    my $events = $c->model('Statistics')->all_events;

    $c->res->content_type($c->stash->{serializer}->mime_type . '; charset=utf-8');
    $c->res->body(encode_json($events));
}

sub type_info : Chained('root') PathPart('type-info') Args(1) {
    my ($self, $c, $type_name) = @_;

    my $type_model_name = eval { type_to_model($type_name) };

    $self->detach_with_error($c, "unknown type: $type_name", HTTP_BAD_REQUEST)
        if $EVAL_ERROR;

    my $type_model = $c->model($type_model_name);

    $self->detach_with_error($c, "unsupported type: $type_name", HTTP_BAD_REQUEST)
        unless $type_model->can('get_all');

    my $cache = $c->model('MB')->cache;
    my $cache_key = "js_${type_name}_info";
    my $response = $cache->get($cache_key);
    my $etag = $cache->get("$cache_key:etag");

    unless (defined $response) {
        my @all_types = $type_model->get_all;
        if ($type_name eq 'language') {
            @all_types = grep { $_->frequency != 0 } @all_types;
        } elsif ($type_name eq 'script') {
            @all_types = grep { $_->frequency != 1 } @all_types;
        }
        my $response_obj = {
            "${type_name}_list" => \@all_types,
        };
        my $encoded_json = $c->json_canonical_utf8->encode($response_obj);
        gzip(\$encoded_json => \$response) or die qq(gzip failed: $GzipError);
        $cache->set($cache_key, $response);
        $etag = undef;
    }

    unless (defined $etag) {
        $etag = md5_hex($response);
        $cache->set("$cache_key:etag", $etag);
    }

    $c->res->content_type('application/json; charset=utf-8');
    $c->res->content_encoding('gzip');
    $c->response->headers->etag($etag);
    $c->res->body($response);
}

sub find_possible_spammers : Chained('root') PathPart('find-possible-spammers') {
    my ($self, $c) = @_;

    $self->cookie_login_or_error($c, 'you are not logged in');

    unless ($c->user->is_account_admin) {
        $self->detach_with_error($c, 'you are not an account admin');
    }

    my $query_params = $c->req->query_params;
    my %args = (
        op => $query_params->{op},
        id => $query_params->{id},
        limit => 50,
    );

    unless (defined $args{op}) {
        $self->detach_with_error($c, q('op' parameter not specified));
    }
    unless (defined $args{id}) {
        $self->detach_with_error($c, q('id' parameter not specified));
    }
    if ($args{op} !~ /^[gl]te?$/) {
        $self->detach_with_error($c, q(malformed 'op' parameter));
    }
    unless (is_database_row_id($args{id})) {
        $self->detach_with_error($c, q(malformed 'id' parameter));
    }

    my @users = $c->model('Editor')->find_possible_spammers(%args);

    $c->res->content_type('application/json; charset=utf-8');
    $c->res->body(encode_json({
        users => [map { $c->unsanitized_editor_json($_) } @users],
    }));
}

sub mark_spammer : Chained('root') PathPart('mark-spammer') Args(1) {
    my ($self, $c, $user_id) = @_;

    $c->forward('/user/cookie_login');

    $c->res->content_type('text/plain; charset=utf-8');

    unless ($c->user_exists) {
        $c->res->body('you are not logged in');
        $c->res->status(400);
        return;
    }

    unless ($c->user->is_account_admin) {
        $c->res->body('you are not an account admin');
        $c->res->status(400);
        return;
    }

    unless (is_database_row_id($user_id)) {
        $c->res->body('malformed user id');
        $c->res->status(400);
        return;
    }

    my $editor = $c->model('Editor')->get_by_id($user_id);

    unless ($editor) {
        $c->res->body("editor $user_id does not exist");
        $c->res->status(400);
        return;
    }

    if ($editor->deleted) {
        $c->res->body("editor $user_id is deleted");
        $c->res->status(400);
        return;
    }

    my %privilege_updates = (spammer => 1);

    my $undo_param = $c->req->query_params->{undo};
    if (defined $undo_param) {
        unless (is_positive_integer($undo_param)) {
            $c->res->body('malformed undo parameter');
            $c->res->status(400);
            return;
        }
        my $undo = $undo_param & (
            $ADDING_NOTES_DISABLED_FLAG |
            $EDITING_DISABLED_FLAG |
            $SPAMMER_FLAG |
            $VOTING_DISABLED_FLAG
        );
        if ($undo != $undo_param) {
            $c->res->body('unsupported undo flags');
            $c->res->status(400);
            return;
        }
        if ($undo & $SPAMMER_FLAG) {
            $privilege_updates{spammer} = 0;
        }
        if ($undo & $EDITING_DISABLED_FLAG) {
            $privilege_updates{editing_disabled} = 0;
        }
        if ($undo & $VOTING_DISABLED_FLAG) {
            $privilege_updates{voting_disabled} = 0;
        }
        if ($undo & $ADDING_NOTES_DISABLED_FLAG) {
            $privilege_updates{adding_notes_disabled} = 0;
        }
    }

    if ($privilege_updates{spammer} && $editor->is_spammer) {
        $c->res->body("editor $user_id is already marked as spammer");
        $c->res->status(400);
        return;
    }

    $c->model('Editor')->update_privileges($editor, \%privilege_updates);

    if ($privilege_updates{spammer}) {
        $c->forward('/discourse/log_out', [$editor]);
    }

    $c->res->body('ok');
    $c->res->status(200);
}

sub detach_with_error : Private {
    my ($self, $c, $error, $status) = @_;

    $c->res->content_type('application/json; charset=utf-8');
    $c->res->body(encode_json({
        error => (blessed($error) ? "$error" : $error),
    }));
    $c->res->status($status // HTTP_BAD_REQUEST);
    $c->detach;
}

sub critical_error : Private {
    my ($self, $c, $error, $status) = @_;

    $c->stash->{error_body_in_stash} = 1;
    $c->stash->{body} = encode_json({
        error => (blessed($error) ? "$error" : $error),
    });
    $c->stash->{status} = $status // HTTP_BAD_REQUEST;
    die $error;
}

sub get_json_request_body : Private {
    my ($self, $c) = @_;

    my $body = $c->req->body;
    $self->detach_with_error($c, 'empty request') unless $body;

    my $json_string = <$body>;
    my $decoded_object = eval { decode_json($json_string) };

    $self->detach_with_error($c, "$EVAL_ERROR") if $EVAL_ERROR;

    return $decoded_object;
}

sub cookie_login_or_error : Private {
    my ($self, $c, $error) = @_;

    $c->forward('/user/cookie_login');
    $self->detach_with_error($c, $error) unless $c->user_exists;
}

sub check_login : Chained('root') PathPart('check-login') {
    my ($self, $c) = @_;

    $c->forward('/user/cookie_login');

    $c->res->content_type('application/json; charset=utf-8');
    $c->res->headers->header(
        'Cache-Control' => 'private, no-store',
        'Expires' => '0',
        'Pragma' => 'no-cache',
    );
    $c->res->status(HTTP_OK);

    my $user = $c->user;
    $c->res->body(encode_json({
        id => defined $user ? (0 + $user->id) : undef,
        name => defined $user ? $user->name : undef,
    }));
}

no Moose;
1;

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2010 MetaBrainz Foundation

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut
