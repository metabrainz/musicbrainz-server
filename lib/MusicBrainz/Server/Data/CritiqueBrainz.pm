package MusicBrainz::Server::Data::CritiqueBrainz;

use Moose;
use DBDefs;
use HTTP::Date qw( str2time );
use JSON;
use Readonly;
use Text::Markdown qw( markdown );
use URI;
use MusicBrainz::Server::Data::Utils qw( non_empty );
use aliased 'MusicBrainz::Server::Entity::CritiqueBrainz::Review';
use aliased 'MusicBrainz::Server::Entity::CritiqueBrainz::User';

with 'MusicBrainz::Server::Data::Role::Context';

# Review summaries are shown in entity sidebars and change rarely, so they are
# cached instead of being fetched from CritiqueBrainz on every page view.
Readonly my $REVIEW_CACHE_TIMEOUT => 60 * 60; # 1 hour
# When CritiqueBrainz can't be reached, remember that for a short while so
# that every page view doesn't wait for another timeout.
Readonly my $REVIEW_FAILURE_CACHE_TIMEOUT => 60 * 5; # 5 minutes
# The sidebar is optional; don't hold a page for long waiting on it.
Readonly my $REVIEW_REQUEST_TIMEOUT => 2;

sub load_display_reviews {
    my ($self, $entity) = @_;

    my $summary = $self->_get_review_summary($entity);
    return unless $summary && !$summary->{failed};

    $entity->review_count($summary->{count});
    $entity->most_recent_review(_parse_review($summary->{most_recent}));

    if ($entity->review_count > 1 && $summary->{most_popular}) {
        $entity->most_popular_review(_parse_review($summary->{most_popular}));
    }
}

sub _review_cache_key {
    my ($entity) = @_;
    return 'critiquebrainz:review_summary:' . $entity->entity_type . ':' . $entity->gid;
}

sub _get_review_summary {
    my ($self, $entity) = @_;

    my $key = _review_cache_key($entity);
    my $cache = $self->c->cache_manager->cache('critiquebrainz');

    my $summary = $cache->get($key);
    return $summary if $summary;

    $summary = $self->_fetch_review_summary($entity);
    if ($summary) {
        $cache->set($key => $summary, $summary->{partial}
            ? $REVIEW_FAILURE_CACHE_TIMEOUT
            : $REVIEW_CACHE_TIMEOUT);
    } else {
        $summary = { failed => 1 };
        $cache->set($key => $summary, $REVIEW_FAILURE_CACHE_TIMEOUT);
    }

    return $summary;
}

sub _fetch_review_summary {
    my ($self, $entity) = @_;

    my $url = URI->new(DBDefs->CRITIQUEBRAINZ_SERVER . '/ws/1/review/');

    my %params = (
        entity_id => $entity->gid,
        entity_type => $entity->entity_type,
        offset => 0,
        limit => 1,
        review_type => 'review', # Get only text reviews, not bare ratings
        sort => 'published_on',
    );

    $url->query_form(%params);

    my $content = $self->_get_review($url->as_string);
    return unless $content;

    my %summary = (
        count => $content->{count},
        most_recent => $content->{reviews}[0],
    );

    if (($content->{count} // 0) > 1) {
        $params{sort} = 'rating';
        $url->query_form(%params);

        $content = $self->_get_review($url->as_string);
        if ($content) {
            $summary{most_popular} = $content->{reviews}[0];
        } else {
            # Still show what we have, but retry soon.
            $summary{partial} = 1;
        }
    }

    return \%summary;
}

sub _get_review {
    my ($self, $url) = @_;

    my $lwp = $self->c->lwp;
    my $timeout = $lwp->timeout;
    $lwp->timeout($REVIEW_REQUEST_TIMEOUT);
    my $response = eval { $lwp->get($url) };
    $lwp->timeout($timeout);

    $response or return;
    $response->is_success or return;

    my $review = eval { decode_json($response->content) };
    return $review;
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
