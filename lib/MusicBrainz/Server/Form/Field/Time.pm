package MusicBrainz::Server::Form::Field::Time;
use strict;
use warnings;

use HTML::FormHandler::Moose;

use MusicBrainz::Server::Translation qw( l );
use MusicBrainz::Server::Validation qw( is_12h_time is_valid_time );

extends 'HTML::FormHandler::Field::Text';

has '+deflate_method' => (
    default => sub { \&format_time },
);

sub validate {
    my $self = shift;
    my $value = $self->value;

    return 1 if is_valid_time($value);

    if (is_12h_time($value)) {
        $self->add_error(l(
            'The time field should use the 24h format and two ' .
            'digits for the hour (08:15 or 20:15 instead of 8:15).',
        ));
    } else {
        $self->add_error(l('This is not a valid time.'));
    }
    return 0;
}

sub format_time {
    my ($self, $value) = @_;
    return $value ? $value->strftime('%H:%M') : undef;
}

1;
