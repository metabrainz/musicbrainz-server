package MusicBrainz::Server::ControllerUtils::BeginnerLimits;
use strict;
use warnings;

use HTML::Entities qw( decode_entities );
use List::AllUtils qw( max );
use POSIX qw( ceil );
use URI;
use MusicBrainz::Server::Constants qw(
    $EDIT_HISTORIC_ADD_RELEASE
    $EDIT_RELEASE_CREATE
);
use MusicBrainz::Server::Translation qw( l ln );

use Sub::Exporter -setup => {
    exports => [qw(
        beginner_limit_error
        beginner_limit_message
        beginner_limit_warning
        beginner_limit_text
        detach_if_beginner_limit_reached
        remaining_edits
    )],
};

sub remaining_edits {
    my ($c) = @_;

    my $value = $c->req->header('MB-Remaining-Edits');
    return defined $value && $value =~ /^[0-9]{1,9}$/ ? 0 + $value : 0;
}

sub beginner_limit_error {
    my ($c, %opts) = @_;

    my $exceeded = $c->model('Edit')->beginner_limit_exceeded($c->user, %opts)
        or return undef;
    return beginner_limit_message($c->user, $exceeded);
}

sub detach_if_beginner_limit_reached {
    my ($c, %opts) = @_;

    my $exceeded = $c->model('Edit')->beginner_limit_exceeded($c->user, %opts)
        or return;
    $c->detach('/beginner_limit_reached', [$exceeded]);
}

sub _format_wait {
    my ($seconds) = @_;

    my $total_minutes = ceil($seconds / 60);
    $total_minutes = 1 if $total_minutes < 1;
    my $hours = int($total_minutes / 60);
    my $minutes = $total_minutes % 60;

    my $hours_text = ln('{num} hour', '{num} hours', $hours, { num => $hours });
    my $minutes_text = ln('{num} minute', '{num} minutes', $minutes, { num => $minutes });

    return $minutes_text unless $hours;
    return $hours_text unless $minutes;
    return l('{hours} and {minutes}', {
        hours => $hours_text,
        minutes => $minutes_text,
    });
}

sub _added_releases_url {
    my ($editor) = @_;

    my $uri = URI->new('/search/edits');
    $uri->query_form(
        auto_edit_filter => '',
        order => 'desc',
        negation => 0,
        combinator => 'and',
        'conditions.0.field' => 'editor',
        'conditions.0.operator' => '=',
        'conditions.0.name' => $editor->name,
        'conditions.0.args.0' => $editor->id,
        'conditions.1.field' => 'type',
        'conditions.1.operator' => '=',
        'conditions.1.args' => join(',', $EDIT_RELEASE_CREATE, $EDIT_HISTORIC_ADD_RELEASE),
    );
    return $uri->as_string;
}

sub _link {
    my ($href) = @_;

    return { href => $href, target => '_blank' };
}

sub beginner_limit_message {
    my ($editor, $status) = @_;

    my %args = (
        beginner_doc => _link('https://wiki.musicbrainz.org/Editor'),
        num => $status->{limit},
        time => _format_wait($status->{wait}),
    );

    if ($status->{kind} eq 'release') {
        return l(
            'As a {beginner_doc|beginner editor}, you are limited to {num} new releases added per day. You can add a new release in {time}. In the meantime, consider improving the {added|releases you have already added} by submitting additional information such as {relationships_doc|relationships}, {cover_art_doc|cover art}, or genres.',
            {
                %args,
                added => _link(_added_releases_url($editor)),
                relationships_doc => _link('/doc/How_to_Use_the_Relationship_Editor'),
                cover_art_doc => _link('/doc/How_to_Add_Cover_Art'),
            },
        );
    }

    if ($status->{kind} eq 'cover_art') {
        return l(
            'As a {beginner_doc|beginner editor}, you are limited to {num} new cover art images added per day. You can add new cover art in {time}.',
            \%args,
        );
    }

    return l(
        'As a {beginner_doc|beginner editor}, you are limited to {num} edits entered per day. You can enter new edits in {time}.',
        \%args,
    );
}

sub beginner_limit_warning {
    my ($status) = @_;

    return undef unless $status->{kind} eq 'release';

    my @expiries = (@{ $status->{expiries} }, 24 * 60 * 60);
    my $index = max(0, $status->{count} + 1 - $status->{limit});

    return l(
        'As a {beginner_doc|beginner editor}, you are limited to {num} new releases added per day. This will be the last release you can add for {time}.',
        {
            beginner_doc => _link('https://wiki.musicbrainz.org/Editor'),
            num => $status->{limit},
            time => _format_wait($expiries[$index]),
        },
    );
}

sub beginner_limit_text {
    return decode_entities(beginner_limit_message(@_) =~ s/<[^>]*>//gr);
}

1;

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2026 MetaBrainz Foundation

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut
