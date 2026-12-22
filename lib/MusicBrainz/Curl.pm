package MusicBrainz::Curl;

use strict;
use warnings;

use Carp qw( croak );
use DBDefs;
use English;
use HTTP::Response;
use Net::Curl::Easy qw(
    CURLOPT_FOLLOWLOCATION
    CURLOPT_HEADERFUNCTION
    CURLOPT_MAXREDIRS
    CURLOPT_NOSIGNAL
    CURLOPT_PROTOCOLS_STR
    CURLOPT_QUICK_EXIT
    CURLOPT_TIMEOUT_MS
    CURLOPT_URL
    CURLOPT_USERAGENT
    CURLOPT_WRITEDATA
);
use POSIX qw( ceil );
use Scalar::Util qw( blessed );

sub new {
    my ($class, %args) = @_;

    my $timeout = $args{timeout};
    croak 'A positive timeout is required' unless $timeout && $timeout > 0;

    my $curl = Net::Curl::Easy->new;
    # See https://curl.se/libcurl/c/curl_easy_setopt.html for options.
    $curl->setopt(CURLOPT_USERAGENT, DBDefs->LWP_USER_AGENT);
    $curl->setopt(CURLOPT_PROTOCOLS_STR, 'http,https');
    $curl->setopt(CURLOPT_FOLLOWLOCATION, 1);
    $curl->setopt(CURLOPT_MAXREDIRS, 7);
    $curl->setopt(CURLOPT_TIMEOUT_MS, ceil($timeout * 1000));
    $curl->setopt(CURLOPT_NOSIGNAL, 1);
    $curl->setopt(CURLOPT_QUICK_EXIT, 1);

    my $head = '';
    $curl->setopt(CURLOPT_HEADERFUNCTION, sub {
        my (undef, $line) = @_;
        # Keep only the last response's headers (e.g. after redirects).
        $head = '' if $line =~ m{\AHTTP/};
        $head .= $line;
        # libcurl requires the line's length (or the request fails).
        return length $line;
    });

    return bless { handle => $curl, head => \$head }, $class;
}

sub get {
    my ($self, $url) = @_;

    my $curl = $self->{handle};
    my $content = '';

    $curl->setopt(CURLOPT_URL, "$url");
    $curl->setopt(CURLOPT_WRITEDATA, \$content);

    my $success = eval { $curl->perform; 1 };
    my $error = $EVAL_ERROR;
    my $head = ${ $self->{head} };
    $self->_clear;

    unless ($success) {
        die $error
            unless blessed $error && $error->isa('Net::Curl::Easy::Code');

        return HTTP::Response->new(
            500,
            "$error",
            ['Client-Warning' => 'Internal response'],
        );
    }

    my $response = HTTP::Response->parse($head);
    $response->content($content);
    return $response;
}

sub _clear {
    my ($self) = @_;

    ${ $self->{head} } = '';
    my $curl = $self->{handle};
    $curl->setopt(CURLOPT_URL, undef);
    $curl->setopt(CURLOPT_WRITEDATA, undef);
}

1;

=head1 NAME

MusicBrainz::Curl

=head1 SYNOPSIS

    my $curl = MusicBrainz::Curl->new(timeout => 2);
    my $response = $curl->get($url);
    if ($response->is_success) { ... }

=head1 DESCRIPTION

A wrapper around L<Net::Curl::Easy> for requests that need a hard limit
on their total duration. (The C<timeout> of L<LWP::UserAgent> only limits
how long the connection may be inactive.)

C<timeout> is required. It's in seconds, may be fractional, and applies to
each request.

Create one instance per group of related requests. Connections are reused
within an instance, but an instance must not be shared across a C<fork>.

=head1 METHODS

=head2 get($url)

Returns an L<HTTP::Response>. As with L<LWP::UserAgent>, connection errors
and timeouts don't die, but return a 500 response having a C<Client-Warning>
header.

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2026 MetaBrainz Foundation

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut
