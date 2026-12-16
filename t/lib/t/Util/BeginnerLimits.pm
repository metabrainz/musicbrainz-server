package t::Util::BeginnerLimits;
use strict;
use warnings;

use DBDefs;
use DBDefs::Default;
use Hook::LexWrap;
use MusicBrainz::Server::Constants qw( $BEGINNER_FLAG );

use Sub::Exporter -setup => {
    exports => [qw( make_beginner wrap_beginner_limits )],
};

sub make_beginner {
    my ($c, $editor_id) = @_;

    $c->sql->do(
        'UPDATE editor SET privs = privs | ? WHERE id = ?',
        $BEGINNER_FLAG,
        $editor_id,
    );
}

our @LIMIT_SETTINGS = qw(
    BEGINNER_DAILY_RELEASE_ADD_LIMIT
    BEGINNER_DAILY_COVER_ART_ADD_LIMIT
    BEGINNER_DAILY_EDIT_LIMIT
);

sub wrap_beginner_limits {
    my (%limits) = @_;

    no strict 'refs';
    return [map {
        my $setting = $_;
        my $limit = $limits{$setting};
        my $dbdefs = defined &{"DBDefs::$setting"} ? 'DBDefs' : 'DBDefs::Default';
        wrap "${dbdefs}::$setting", pre => sub { $_[-1] = $limit };
    } @LIMIT_SETTINGS];
}

1;

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2026 MetaBrainz Foundation

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut
