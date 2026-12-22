package MusicBrainz::Server::Data::CritiqueBrainz;

use Moose;
use DBDefs;
use HTTP::Date qw( str2time );
use JSON;
use Readonly;
use Text::Markdown qw( markdown );
use URI;
use MusicBrainz::Curl;
use MusicBrainz::Server::Data::Utils qw( non_empty );
use aliased 'MusicBrainz::Server::Entity::CritiqueBrainz::Review';
use aliased 'MusicBrainz::Server::Entity::CritiqueBrainz::User';

with 'MusicBrainz::Server::Data::Role::Context';

# Review summaries are shown in entity sidebars and change rarely, so they are
# cached instead of being fetched from CritiqueBrainz on every page view.
Readonly my $REVIEW_CACHE_TIMEOUT => 24 * 60 * 60; # 1 day
# When CritiqueBrainz can't be reached, remember that for a short while so
# that every page view doesn't wait for another timeout.
Readonly my $REVIEW_FAILURE_CACHE_TIMEOUT => 60 * 5; # 5 minutes
# The sidebar is optional; don't hold a page for long waiting on it.
Readonly my $REVIEW_REQUEST_TIMEOUT => 2;

Readonly my %REVIEW_SORTS => (
    recent => 'published_on',
    popular => 'rating',
);

sub load_review_count {
    my ($self, $entity) = @_;

    my $cached = $self->_get_cached_reviews($entity, 'recent');
    my $recent = $cached->{recent} //
        $self->_fetch_review(_build_curl(), $entity, 'recent');
    return if $recent->{failed};

    $entity->review_count($recent->{count});
}

sub load_display_reviews {
    my ($self, $entity) = @_;

    my $curl = _build_curl();
    my $cached = $self->_get_cached_reviews($entity, 'recent', 'popular');
    my $recent = $cached->{recent} //
        $self->_fetch_review($curl, $entity, 'recent');
    return if $recent->{failed};

    $entity->review_count($recent->{count});
    $entity->most_recent_review(_parse_review($recent->{review}));
    return unless $entity->review_count > 1;

    my $popular = $cached->{popular} //
        $self->_fetch_review($curl, $entity, 'popular');
    return if $popular->{failed};

    $entity->most_popular_review(_parse_review($popular->{review}));
}

sub _build_curl {
    return MusicBrainz::Curl->new(timeout => $REVIEW_REQUEST_TIMEOUT);
}

sub _cache {
    my ($self) = @_;
    return $self->c->cache_manager->cache('critiquebrainz');
}

sub _review_cache_key {
    my ($entity, $kind) = @_;
    return join q(:), 'critiquebrainz:review', $kind, $entity->entity_type, $entity->gid;
}

sub _get_cached_reviews {
    my ($self, $entity, @kinds) = @_;

    my %keys = map { $_ => _review_cache_key($entity, $_) } @kinds;
    my $cached = $self->_cache->get_multi(values %keys);
    return { map { $_ => $cached->{$keys{$_}} } @kinds };
}

sub _fetch_review {
    my ($self, $curl, $entity, $kind) = @_;

    my $url = URI->new(DBDefs->CRITIQUEBRAINZ_INTERNAL_SERVER . '/ws/1/review/');

    $url->query_form(
        entity_id => $entity->gid,
        entity_type => $entity->entity_type,
        offset => 0,
        limit => 1,
        review_type => 'review', # Get only text reviews, not bare ratings
        sort => $REVIEW_SORTS{$kind},
    );

    my $response = $curl->get($url);
    my $content = $response->is_success
        ? eval { decode_json($response->content) }
        : undef;

    my $result = $content
        ? { count => $content->{count}, review => $content->{reviews}[0] }
        : { failed => 1 };

    $self->_cache->set(
        _review_cache_key($entity, $kind) => $result,
        $content ? $REVIEW_CACHE_TIMEOUT : $REVIEW_FAILURE_CACHE_TIMEOUT,
    );

    return $result;
}

sub _parse_review {
    my ($data) = @_;

    return undef unless $data;

    return Review->new(
        id => $data->{id},
        created => DateTime->from_epoch(epoch => str2time($data->{created})),
        body => non_empty($data->{text}) ? markdown($data->{text}) : '',
        author => User->new(id => $data->{user}{id}, name => $data->{user}{display_name}),
        # CB rates 1-5, massage for parity with MB ratings
        rating => $data->{rating} ? $data->{rating} * 20 : undef,
    );
}

__PACKAGE__->meta->make_immutable;
no Moose;

1;

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2015 MetaBrainz Foundation

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut
