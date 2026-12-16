package MusicBrainz::Server::Data::Edit;
use Moose;
use namespace::autoclean;

use 5.18.2;

use Carp qw( carp croak confess );
use DBDefs;
use Data::Dumper::Concise;
use Data::OptList;
use DateTime;
use DateTime::Format::Duration;
use DateTime::Format::Pg;
use Encode qw( decode );
use Try::Tiny;
use List::AllUtils qw( any max min uniq zip );
use MusicBrainz::Server::Data::Editor;
use MusicBrainz::Server::Data::Utils qw(
    contains_string
    non_empty
    type_to_model
);
use MusicBrainz::Server::EditRegistry;
use MusicBrainz::Server::Edit::Exceptions;
use MusicBrainz::Server::Constants qw(
    :edit_status
    :vote
    $AUTO_EDITOR_FLAG
    $BEGINNER_FLAG
    $EDIT_RELEASE_ADD_COVER_ART
    $EDIT_RELEASE_CREATE
    $EDIT_RELEASEGROUP_CREATE
    $UNTRUSTED_FLAG
    $MINIMUM_RESPONSE_PERIOD
    $LIMIT_FOR_EDIT_LISTING
    $OPEN_EDIT_DURATION
    $EDITOR_MODBOT
    entities_with
    %ENTITIES );
use MusicBrainz::Server::Data::Utils qw( placeholders );
use JSON::XS;

use aliased 'MusicBrainz::Server::Entity::Subscription::Active' => 'ActiveSubscription';
use aliased 'MusicBrainz::Server::Entity::CollectionSubscription';
use aliased 'MusicBrainz::Server::Entity::EditorSubscription';

extends 'MusicBrainz::Server::Data::Entity';

my $EDIT_IDS_FOR_COLLECTION_SQL =
  join(' UNION ',
       map {
           my $type = $_;
           my $coll_table = "editor_collection_${type}";
           my $edit_table = "edit_${type}";
           "SELECT ${edit_table}.edit FROM ${edit_table}
              JOIN ${coll_table} ON ${edit_table}.${type} = ${coll_table}.${type}
            WHERE ${coll_table}.collection = ?"
       } entities_with('collections'),
      );

sub _table
{
    return 'edit JOIN edit_data ON edit.id = edit_data.edit';
}

sub _build_columns
{
    return join q(, ), qw(
        edit.id
        edit.editor
        edit.open_time
        edit.expire_time
        edit.close_time
        edit_data.data
        edit.language
        edit.type
        edit.autoedit
        edit.status
    );
}

has '_columns' => (
    is => 'ro',
    isa => 'Str',
    lazy => 1,
    builder => '_build_columns',
);

sub _new_from_row
{
    my ($self, $row) = @_;

    # Readd the class marker
    my $class = MusicBrainz::Server::EditRegistry->class_from_type($row->{type})
        or confess 'Could not look up class for type '.$row->{type};

    state $json = JSON::XS->new;
    my $data = $json->decode($row->{data});

    my $edit = $class->new({
        c => $self->c,
        id => $row->{id},
        editor_id => $row->{editor},
        created_time => $row->{open_time},
        expires_time => $row->{expire_time},
        auto_edit => $row->{autoedit},
        status => $row->{status},
        raw_data => $row->{data},
    });
    $edit->language_id($row->{language}) if $row->{language};
    try {
        $edit->restore($data);
    }
    catch {
        my $err = $_;
        warn $err;
        $edit->clear_data;
    };
    $edit->close_time($row->{close_time}) if defined $row->{close_time};
    return $edit;
}

sub run_query {
    my ($self, $query, $limit, $offset) = @_;

    $self->query_to_list_limited(
        $query->as_string,
        [$query->arguments],
        $limit,
        $offset,
    );
}

# Load an edit from the DB and try to get an exclusive lock on it
sub get_by_id_and_lock
{
    my ($self, $id) = @_;

    my $query =
        'SELECT id FROM edit ' .
        'WHERE id = ? FOR UPDATE NOWAIT';
    my $row = $self->sql->select_single_row_hash($query, $id);
    return unless defined $row;

    my $edit = $self->get_by_id($id);
    return $edit;
}

sub get_max_id
{
    my ($self) = @_;

    return $self->sql->select_single_value('SELECT max(id) FROM edit');
}

sub find
{
    my ($self, $p, $limit, $offset) = @_;

    my (@pred, @args);
    for my $type (entities_with('edit_table')) {
        next unless exists $p->{$type};
        my $ids = delete $p->{$type};

        my @ids = ref $ids ? @$ids : $ids;
        push @args, @ids;

        my $subquery;
        if (@ids == 1) {
            $subquery = "SELECT edit FROM edit_$type WHERE $type = ?";
        }
        else {
            my $placeholders = placeholders(@ids);
            $subquery = "SELECT edit FROM edit_$type
                          WHERE $type IN ($placeholders)
                       GROUP BY edit HAVING count(*) = ?";
            push @args, scalar @ids;
        }

        push @pred, "id IN ($subquery)";
    }

    while (my ($param, $value) = each %$p) {
        my @values = ref($value) ? @$value : ($value);
        next unless @values;
        push @pred, (join ' OR ', (("$param = ?") x @values));
        push @args, @values;
    }

    my $query = 'SELECT ' . $self->_columns . ' FROM ' . $self->_table;
    $query .= ' WHERE ' . join ' AND ', map { "($_)" } @pred if @pred;
    $query .= ' ORDER BY id DESC LIMIT ' . $LIMIT_FOR_EDIT_LISTING;

    $self->query_to_list_limited($query, \@args, $limit, $offset);
}

sub find_by_collection
{
    my ($self, $collection_id, $limit, $offset, $status, $hide_own, $editor_id) = @_;

    my (@conditions, @args);
    my $query_conditions = '';

    if (defined $status) {
        push @conditions, 'status = ?';
        push @args, $status;
    }

    if ($hide_own) {
        push @conditions, 'editor != ?';
        push @args, $editor_id;
    }

    if (@conditions) {
        $query_conditions = ' WHERE ' . (join ' AND ', @conditions);
    }

    my $query = 'SELECT ' . $self->_columns . ' FROM ' . $self->_table . "
                      JOIN ($EDIT_IDS_FOR_COLLECTION_SQL) relevant_edits
                        ON relevant_edits.edit = edit.id
                  $query_conditions
                  ORDER BY edit.id DESC
                  LIMIT $LIMIT_FOR_EDIT_LISTING";
        # XXX Do not rewrite this query without extensive performance tests
        # on both small and large collections!
        # Various other forms have been tried (IN, EXISTS clauses both
        # individually per entity type and on a UNION subquery, CTEs), but
        # they all perform drastically worse on Postgres 9.1 at least. The
        # reason is for clauses in the WHERE part that Postgres massively
        # misestimates their selectivity, using its default value of 0.5
        # (i.e. every other row in the edit table is expected to match),
        # even though the row estimate for the subquery is largely correct
        # and would provide a (far lower) upper bound on the possible
        # number of matched rows in the outer query. The bogus row estimate
        # then tempts the query planner into using a merge join between the
        # subquery and the edit table that for small collections (less than
        # 500 edits) will need to read the whole table.

    $self->query_to_list_limited(
        $query,
        [($collection_id) x entities_with('collections'), @args],
        $limit,
        $offset,
    );
}

sub find_for_subscription
{
    my ($self, $subscription) = @_;
    if ($subscription->isa(EditorSubscription)) {
        my $query = 'SELECT ' . $self->_columns . ' FROM ' . $self->_table .
                    ' WHERE id > ? AND editor = ? AND status IN (?, ?) ORDER BY id';

        $self->query_to_list(
            $query,
            [
                $subscription->last_edit_sent,
                $subscription->subscribed_editor_id,
                $STATUS_OPEN,
                $STATUS_APPLIED,
            ],
        );
    }
    elsif ($subscription->isa(CollectionSubscription)) {
        return () if (!$subscription->available);

        my $query = 'SELECT ' . $self->_columns . ' FROM ' . $self->_table . "
                      JOIN ($EDIT_IDS_FOR_COLLECTION_SQL) relevant_edits
                        ON relevant_edits.edit = edit.id
                      WHERE id > ? AND status IN (?, ?) ORDER BY id";

        $self->query_to_list(
            $query,
            [
                ($subscription->target_id) x entities_with('collections'),
                $subscription->last_edit_sent,
                $STATUS_OPEN,
                $STATUS_APPLIED,
            ],
        );
    }
    elsif ($subscription->does(ActiveSubscription)) {
        my $type = $subscription->type;
        my $query = 'SELECT ' . $self->_columns . ' FROM ' . $self->_table .
            " WHERE id IN (SELECT edit FROM edit_$type WHERE $type = ?) " .
            '   AND id > ? AND status IN (?, ?) ORDER BY id';
        $self->query_to_list(
            $query,
            [
                $subscription->target_id,
                $subscription->last_edit_sent,
                $STATUS_OPEN,
                $STATUS_APPLIED,
            ],
        );
    }
    else {
        return ();
    }
}

sub find_by_voter
{
    my ($self, $voter_id, $limit, $offset) = @_;
    my $query =
        'SELECT ' . $self->_columns . '
           FROM ' . $self->_table . '
           JOIN vote ON vote.edit = edit.id
          WHERE vote.editor = ? AND vote.superseded = FALSE
       ORDER BY vote_time DESC
          LIMIT ' . $LIMIT_FOR_EDIT_LISTING;

    $self->query_to_list_limited(
        $query,
        [$voter_id],
        $limit,
        $offset,
    );
}

sub find_all_open
{
    my ($self, $limit, $offset) = @_;
    my $query =
        'SELECT ' . $self->_columns . '
           FROM ' . $self->_table . '
          WHERE status = ?
       ORDER BY id ASC
          LIMIT ' . $LIMIT_FOR_EDIT_LISTING;

    $self->query_to_list_limited(
        $query,
        [$STATUS_OPEN],
        $limit,
        $offset,
    );
}

sub find_open_for_editor
{
    my ($self, $editor_id, $limit, $offset) = @_;
    my $query =
        'SELECT ' . $self->_columns . '
           FROM ' . $self->_table . '
          WHERE status = ?
            AND editor != ?
            AND NOT EXISTS (
                SELECT TRUE FROM vote
                 WHERE vote.edit = edit.id
                   AND vote.editor = ?
                   AND vote.superseded = FALSE
                )
       ORDER BY id ASC
          LIMIT ' . $LIMIT_FOR_EDIT_LISTING;

    $self->query_to_list_limited(
        $query,
        [$STATUS_OPEN, $editor_id, $editor_id],
        $limit,
        $offset,
    );
}

my @BEGINNER_DAILY_LIMITS = (
    {
        kind => 'release',
        setting => 'BEGINNER_DAILY_RELEASE_ADD_LIMIT',
        edit_type => $EDIT_RELEASE_CREATE,
        also_applies_to => [$EDIT_RELEASEGROUP_CREATE],
    },
    {
        kind => 'cover_art',
        setting => 'BEGINNER_DAILY_COVER_ART_ADD_LIMIT',
        edit_type => $EDIT_RELEASE_ADD_COVER_ART,
        also_applies_to => [],
    },
    {
        kind => 'edit',
        setting => 'BEGINNER_DAILY_EDIT_LIMIT',
        edit_type => undef,
        also_applies_to => [],
    },
);

sub recent_edit_expiries {
    my ($self, $editor_id, $edit_type) = @_;

    return $self->sql->select_single_column_array(
        q{SELECT extract(epoch FROM open_time + interval '24 hours' - now())
            FROM edit
           WHERE editor = ?
             AND (?::integer IS NULL OR type = ?)
             AND open_time > now() - interval '24 hours'
        ORDER BY open_time},
        $editor_id,
        $edit_type,
        $edit_type,
    );
}

sub beginner_limit_statuses {
    my ($self, $editor, %opts) = @_;

    return () if $editor->id == $EDITOR_MODBOT || !$editor->is_beginner;

    my @limits = map {
        my $setting = $_->{setting};
        my $limit = DBDefs->$setting;
        defined $limit ? { %$_, limit => 0 + $limit } : ();
    } @BEGINNER_DAILY_LIMITS or return ();

    if ($opts{lock}) {
        $self->sql->do(
            q{SELECT pg_advisory_xact_lock(hashtext('beginner_daily_limit'), ?)},
            $editor->id,
        );
    }

    return map {
        my $expiries = $self->recent_edit_expiries($editor->id, $_->{edit_type});
        +{ %$_, count => scalar @$expiries, expiries => $expiries }
    } @limits;
}

sub beginner_limit_wait {
    my ($self, $status, $planned) = @_;

    my $count = $status->{count};
    my $needed = min($count, max(1, $count + $planned - $status->{limit}));
    return $needed ? 0 + $status->{expiries}[$needed - 1] : 0;
}

sub beginner_limit_exceeded {
    my ($self, $editor, %opts) = @_;

    my @edit_types = @{ $opts{edit_types} // [] };
    my $edit_count = @edit_types + ($opts{other_edits} // 0);
    return undef unless $edit_count;

    for my $status ($self->beginner_limit_statuses($editor, lock => $opts{lock})) {
        my $planned = $edit_count;

        if (defined $status->{edit_type}) {
            my $counted = grep { $_ == $status->{edit_type} } @edit_types;
            my %also_applies_to = map { $_ => 1 } @{ $status->{also_applies_to} };
            next unless $counted || any { $also_applies_to{$_} } @edit_types;
            $planned = max(1, $counted);
        }

        return { %$status, wait => $self->beginner_limit_wait($status, $planned) }
            if $status->{count} + $planned > $status->{limit};
    }

    return undef;
}

sub _enforce_beginner_limits {
    my ($self, $edit) = @_;

    if (my $exceeded = $self->beginner_limit_exceeded(
        $edit->editor,
        edit_types => [$edit->edit_type],
        lock => 1,
    )) {
        MusicBrainz::Server::Edit::Exceptions::BeginnerLimitReached->throw(
            message => "beginner daily $exceeded->{kind} limit reached",
            status => $exceeded,
        );
    }
}

sub find_creation_edit {
    my ($self, $create_edit_type, $entity_id, %args) = @_;
    $args{id_field} ||= 'entity_id';
    my $query =
        'SELECT ' . $self->_columns . '
           FROM ' . $self->_table . '
         WHERE edit.status = ?
           AND edit.type = ?
           AND (edit_data.data->>(?::text))::bigint = ?
         ORDER BY edit.id ASC LIMIT 1';
        # NB. This function is used for cover art too, which uses bigint IDs.
    my ($edit) = $self->query_to_list(
        $query,
        [$STATUS_OPEN, $create_edit_type, $args{id_field}, $entity_id],
    );
    return $edit;
}

sub subscribed_entity_edits {
    my ($self, $editor_id, $only_open, $limit, $offset) = @_;

    my $columns = $self->_columns;
    my $table = $self->_table;
    my @args = ($editor_id); # $1

    push @args, $only_open ? $STATUS_OPEN : $self->_max_open_interval; # $2

    my $edit_filter = sub {
        my ($status_table, $editor_table, $editor_op) = @_;

        my $result;

        if ($only_open) {
            $result = "$status_table.status = \$2\n";
        } else {
            $result = "edit.open_time > now() - interval \$2\n";
        }
        # XXX This won't handle all cases in which an edit is stuck open, but
        # it is significantly faster to leave out the "OR status = 1" filter
        # when showing all recent edits.

        $editor_op //= '=';
        $result .= "AND $editor_table.editor $editor_op \$1\n";
        $result;
    };

    my $entity_sql = join(' UNION ', map {
        my $edit_entity_table = 'edit_' . $_;
        my $edit_status_table = $edit_entity_table;
        my $editor_subscribe_table = 'editor_subscribe_' . $_;
        my $result = <<~"SQL";
            SELECT edit FROM $edit_entity_table
            JOIN $editor_subscribe_table ON $editor_subscribe_table.$_ = $edit_entity_table.$_
            SQL

        # Join with the edit table if
        # (1) this entity doesn't have a materialized edit status (e.g. series), or
        # (2) we're showing recent closed edits too (needs edit.open_time).
        unless ($ENTITIES{$_}{materialized_edit_status} && $only_open) {
            $result .= "JOIN edit ON $edit_entity_table.edit = edit.id\n";
        }

        unless ($ENTITIES{$_}{materialized_edit_status}) {
            $edit_status_table = 'edit';
        }

        $result .= 'WHERE ';
        $result .= $edit_filter->($edit_status_table, $editor_subscribe_table);
        $result;
    } entities_with([['mbid', 'relatable'], ['subscriptions', 'entity']]));

    my $subscriptions_sql = join(' UNION ', map {
        my $type = $_;
        my $coll_table = "editor_collection_${type}";
        my $edit_table = "edit_${type}";

        "SELECT edit, esc.editor FROM ${edit_table}
           JOIN ${coll_table} ON ${edit_table}.${type} = ${coll_table}.${type}
           JOIN editor_subscribe_collection esc ON esc.collection = ${coll_table}.collection
         WHERE esc.available"
    } entities_with('collections'));
    # FIXME: very similar to $EDIT_IDS_FOR_COLLECTION_SQL, should be generalized

    my $query = <<~"SQL";
        SELECT $columns FROM $table
        JOIN (
            $entity_sql
            UNION
            SELECT edit FROM ($subscriptions_sql) ce
            JOIN edit ON ce.edit = edit.id
            WHERE ${\($edit_filter->('edit', 'ce'))}
        ) edits ON edit.id = edits.edit
        WHERE ${\($edit_filter->('edit', 'edit', '!='))}
        AND NOT EXISTS (
            SELECT TRUE FROM vote
            WHERE vote.edit = edit.id
            AND vote.editor = \$1
        )
        ORDER BY id ASC
        LIMIT $LIMIT_FOR_EDIT_LISTING
        SQL

    $self->query_to_list_limited($query, \@args, $limit, $offset, undef,
                                 dollar_placeholders => 1);
}

sub subscribed_editor_edits {
    my ($self, $editor_id, $only_open, $limit, $offset) = @_;

    my @args = ($editor_id, $editor_id);
    my $status_sql;

    if ($only_open) {
        $status_sql = 'AND status = ?';
        push @args, $STATUS_OPEN;
    } else {
        $status_sql = 'AND open_time > now() - interval ?';
        push @args, $self->_max_open_interval;
    }

    my $query =
        'SELECT ' . $self->_columns . ' FROM ' . $self->_table .
        " WHERE editor IN (SELECT subscribed_editor FROM editor_subscribe_editor WHERE editor = ?)
            AND NOT EXISTS (
                SELECT TRUE FROM vote
                 WHERE vote.edit = edit.id
                   AND vote.editor = ?
                   AND vote.superseded = FALSE
                )
            $status_sql
       ORDER BY id ASC
          LIMIT " . $LIMIT_FOR_EDIT_LISTING;

    $self->query_to_list_limited($query, \@args, $limit, $offset);
}

# The maximum time an edit can stay open in normal circumstances.
sub _max_open_duration {
    return $OPEN_EDIT_DURATION->clone->add_duration($MINIMUM_RESPONSE_PERIOD)->add(hours => 1);
}

sub _max_open_duration_search_format {
    my ($self, %opts) = @_;
    my $parser = DateTime::Format::Duration->new(
        pattern => '%s seconds ago',
    );
    return $parser->format_duration($self->_max_open_duration);
}

sub _max_open_interval {
    my ($self, %opts) = @_;
    return DateTime::Format::Pg->format_interval($self->_max_open_duration);
}

sub merge_entities
{
    my ($self, $type, $new_id, @old_ids) = @_;
    my @ids = ($new_id, @old_ids);
    $self->sql->do(
        "DELETE FROM edit_$type
         WHERE (edit, $type) IN (
             SELECT edits.edit, edits.$type
             FROM (
               SELECT * FROM edit_$type
               WHERE $type IN (" . placeholders(@ids) . ")
             ) edits,
             (
               SELECT DISTINCT ON (edit) edit, $type
               FROM edit_$type
               WHERE $type IN (" . placeholders(@ids) . ")
             ) keep
             WHERE edits.edit = keep.edit AND edits.$type != keep.$type
         )",
        @ids, @ids);

    $self->sql->do("UPDATE edit_$type SET $type = ?
              WHERE $type IN (".placeholders(@old_ids).')', $new_id, @old_ids);
}

sub _create_instance {
    my ($self, $previewing, %opts) = @_;

    my $type = delete $opts{edit_type} or croak 'edit_type required';
    my $editor = delete $opts{editor};
    my $editor_id = delete $opts{editor_id};

    if ($editor_id && !$editor) {
        $editor = $self->c->model('Editor')->get_by_id($editor_id);
    }

    croak 'editor required' unless $editor;

    my $class = MusicBrainz::Server::EditRegistry->class_from_type($type)
        or confess "Could not lookup edit type for $type";

    if ($previewing && !$class->does('MusicBrainz::Server::Edit::Role::Preview')) {
        warn "FIXME: $class does not support previewing.\n";
        return undef;
    }

    my $edit = $class->new(
        c => $self->c,
        editor_id => $editor->id,
        editor => $editor,
        preview => $previewing,
    );

    MusicBrainz::Server::Edit::Exceptions::Forbidden->throw
        unless ($editor->id == $EDITOR_MODBOT || $edit->editor_may_edit(\%opts));

    $edit->initialize(%opts);

    return $edit;
}

sub preview {
    my ($self, %opts) = @_;

    delete $opts{privileges};
    return $self->_create_instance(1, %opts);
}

sub create {
    my ($self, %opts) = @_;

    my $privs = delete $opts{privileges} || 0;

    my $edit = $self->_create_instance(0, %opts);

    $self->_enforce_beginner_limits($edit);

    my $conditions = $edit->edit_conditions;

    # Edit conditions allow auto edit and the edit requires no votes
    $edit->auto_edit(1)
        if ($conditions->{auto_edit} && $conditions->{votes} == 0);

    $edit->auto_edit(1)
        if ($conditions->{auto_edit} && $edit->allow_auto_edit);

    # Edit conditions allow auto edit and the user is autoeditor
    $edit->auto_edit(1)
        if ($conditions->{auto_edit} && ($privs & $AUTO_EDITOR_FLAG));

    # Unstrusted user, always go through the edit queue
    $edit->auto_edit(0)
        if ($privs & $UNTRUSTED_FLAG);

    # ModBot can override the rules sometimes
    $edit->auto_edit(1)
        if ($edit->editor_id == $EDITOR_MODBOT && $edit->modbot_auto_edit);

    $edit->insert;

    my $duration = DateTime::Duration->new( days => $conditions->{duration} );
    my $interval = DateTime::Format::Pg->format_interval($duration);

    my $row = {
        editor => $edit->editor_id,
        status => $edit->status,
        type => $edit->edit_type,
        open_time => \'now()',
        expire_time => \"now() + interval '$interval'",
        autoedit => $edit->auto_edit,
        close_time => $edit->close_time,
    };
    my $edit_id = $self->c->sql->insert_row('edit', $row, 'id');
    state $json = JSON::XS->new;
    $row = {
        edit => $edit_id,
        data => $json->encode($edit->to_hash),
    };
    $self->c->sql->insert_row('edit_data', $row);
    $edit->id($edit_id);

    $edit->post_insert;

    $edit->adjust_edit_pending(+1) unless $edit->auto_edit;

    my $ents = $edit->related_entities;
    while (my ($type, $ids) = each %$ents) {
        @$ids = uniq map { $_->id } values %{
            $self->c->model(type_to_model($type))->get_by_any_ids(grep { defined } @$ids);
        };
        @$ids or next;

        my $query = "INSERT INTO edit_$type (edit, $type) VALUES ";
        $query .= join q(, ), ('(?, ?)') x @$ids;
        my @all_ids = ($edit_id) x @$ids;
        $self->c->sql->do($query, zip @all_ids, @$ids);
    }

    # Automatically accept auto-edits on insert
    $edit = $self->get_by_id($edit->id);
    if ($edit->auto_edit) {
        $self->accept($edit);
    }

    $edit = $self->get_by_id($edit->id);

    return $edit;
}

sub load_all
{
    my ($self, @edits) = @_;

    @edits = grep { $_->has_data } @edits;

    my $objects_to_load  = {}; # Objects loaded with get_by_id
    my $post_load_models = {}; # Objects loaded with ->load(after get_by_id)

    for my $edit (@edits) {
        my $edit_references = $edit->foreign_keys;
        while (my ($model, $ids) = each %$edit_references) {
            $objects_to_load->{$model} ||= [];
            if (ref($ids) eq 'ARRAY') {
                $ids = [ uniq grep { non_empty($_) } @$ids ];
            }
            $ids = Data::OptList::mkopt_hash($ids);
            while (my ($object_id, $extra_models) = each %$ids) {
                push @{ $objects_to_load->{$model} }, $object_id;
                if ($extra_models && @$extra_models) {
                    if (!exists $post_load_models->{$model}->{$object_id}) {
                        $post_load_models->{$model}->{$object_id} = $extra_models;
                    } else {
                        for my $extra_model (@$extra_models) {
                            push @{ $post_load_models->{$model}->{$object_id} }, $extra_model
                              unless (contains_string(
                                $post_load_models->{$model}->{$object_id},
                                $extra_model,
                              ));
                        }
                    }
                }
            }
        }
    }

    default_includes($objects_to_load, $post_load_models);

    my $loaded = {};
    my $load_arguments = {};
    while (my ($model, $ids) = each %$objects_to_load) {
        my $m = ref $model ? $model : $self->c->model($model);
        my $loaded_for_model = $m->get_by_any_ids(@$ids);
        $m->load_aliases(values %$loaded_for_model) if $m->can('load_aliases');
        $loaded->{$model} = $loaded_for_model;

        # Now we need to load any extra information about each object
        for my $id (@$ids) {
            for my $extra (@{ $post_load_models->{$model}->{$id} }) {
                $load_arguments->{$extra} ||= [];
                push @{ $load_arguments->{$extra} }, $loaded->{$model}->{$id};
            }
        }
    }

    while (my ($models, $objs) = each %$load_arguments) {
        # $models may be a list of space-separated models to be chain-loaded;
        # i.e. "ModelA ModelB" means to first load via ModelA for the current
        # set of objects, then via ModelB for the result of the first load.
        my @objects = @$objs;
        foreach my $model (split / /, $models) {
            @objects = grep { defined $_ } @objects;
            # ArtistMeta, ReleaseMeta, etc are special models that indicate
            # loading via Artist->load_meta, Release->load_meta, and so on.
            # AreaContainment is another special model for loading via
            # Area->load_containment.
            if ($model =~ /^(.*)Meta$/) {
                $self->c->model($1)->load_meta(@objects);
                @objects = (); # returns no objects
            }
            elsif ($model eq 'AreaContainment') {
                $self->c->model('Area')->load_containment(@objects);
                @objects = (); # returns no objects
            }
            else {
                @objects = $self->c->model($model)->load(@objects);
            }
        }
    }

    for my $edit (@edits) {
        $edit->display_data($edit->build_display_data($loaded));
    }
}

sub load_for_edit_notes {
    my ($self, @edit_notes) = @_;

    my $edits_by_id = $self->get_by_ids(map { $_->edit_id } @edit_notes);

    for my $note (@edit_notes) {
        $note->edit($edits_by_id->{$note->edit_id});

        # XXX Workaround weak_ref in Entity::EditNote.
        my $tmp = $note->{edit};
        undef $note->{edit};
        $note->{edit} = $tmp;
    }

    return;
}

sub default_includes {
    # Additional models that should automatically be included with a model.
    # NB: A list, not a hash, because order may be important.
    my @includes = (
        'Place' => 'Area',
        'Area' => 'AreaContainment',
    );

    my ($objects_to_load, $post_load_models) = @_;
    while (my ($to, $add) = splice @includes, 0, 2) {
        # Add as a post-load model to top-level models
        for my $id (@{ $objects_to_load->{$to} // [] }) {
            $post_load_models->{$to}->{$id} ||= [];
            push @{ $post_load_models->{$to}->{$id} }, $add
              unless (any { $_ =~ /^$add(?: .*|)$/ } @{ $post_load_models->{$to}->{$id} });
        }

        # Add to existing post-load models
        for my $id (values %$post_load_models) {
            for my $models (values %$id) {
                for my $entry (@$models) {
                    $entry .= ' ' . $add if $entry =~ /^(?:.* |)$to$/;
                }
            }
        }
    }
}

# Must be called in a transaction
sub approve
{
    my ($self, $edit, $editor) = @_;

    $self->c->model('Vote')->enter_votes(
        $editor,
        [{
            vote    => $VOTE_APPROVE,
            edit_id => $edit->id,
        }],
    );

    # Apply the changes and close the edit
    $self->accept($edit);
}

sub _do_accept
{
    my ($self, $edit) = @_;

    my $status = try {
        $edit->accept;

        # If this was not an autoedit and the editor is a beginner
        # who can now lose the flag, do that
        unless ($edit->auto_edit) {
            my $editor_id = $edit->editor_id;
            my $editor = $self->c->model('Editor')->get_by_id($editor_id);
            if ($editor->is_beginner && !$editor->is_newbie) {
                # We check if this will be the tenth accepted edit
                my $has_nine_edits =
                    $self->c->sql->select_single_value(<<~"SQL", $editor_id, $STATUS_APPLIED);
                        SELECT 1
                          FROM edit
                         WHERE edit.editor = ?
                           AND edit.autoedit = 0
                           AND edit.status = ?
                        OFFSET 8
                        SQL

                if ($has_nine_edits) {
                    $self->c->sql->do(<<~"SQL", $BEGINNER_FLAG, $editor_id);
                        UPDATE editor
                           SET privs = privs - ?
                         WHERE id = ?
                        SQL
                }
            }
        }

        return $STATUS_APPLIED;
    }
    catch {
        my $err = $_;
        if (ref($err) eq 'MusicBrainz::Server::Edit::Exceptions::FailedDependency') {
            $self->c->model('EditNote')->add_note(
                $edit->id => {
                    editor_id => $EDITOR_MODBOT,
                    text => $err->message,
                },
            );
            return $STATUS_FAILEDDEP;
        }
        elsif (ref($err) eq 'MusicBrainz::Server::Edit::Exceptions::GeneralError') {
            $self->c->model('EditNote')->add_note(
                $edit->id => {
                    editor_id => $EDITOR_MODBOT,
                    text => $err->message,
                },
            );
            return $STATUS_ERROR;
        }
        elsif (ref($err) eq 'MusicBrainz::Server::Edit::Exceptions::NoLongerApplicable') {
            $self->c->model('EditNote')->add_note(
                $edit->id => {
                    editor_id => $EDITOR_MODBOT,
                    text => $err->message,
                },
            );
            return $STATUS_ERROR;
        }
        else {
            die $err;
        }
    };

    return $status;
}

sub _do_reject
{
    my ($self, $edit, $status) = @_;

    $status = try {
        $edit->reject;
        return $status;
    }
    catch {
        my $err = $_;
        if (ref($err) eq 'MusicBrainz::Server::Edit::Exceptions::MustApply') {
            $self->c->model('EditNote')->add_note(
                $edit->id,
                {
                    editor_id => $EDITOR_MODBOT,
                    text => $err,
                 },
            );
            return $STATUS_APPLIED;
        }
        else {
             carp('Could not reject ' . $edit->id . ": $err");
             return $STATUS_ERROR;
        }
    };
    return $status;
}

# Must be called in a transaction
sub accept
{
    my ($self, $edit) = @_;

    confess 'The edit is not open anymore.' if $edit->status != $STATUS_OPEN;
    $self->_close($edit, sub { $self->_do_accept(shift) });
}

# Must be called in a transaction
sub reject
{
    my ($self, $edit, $status) = @_;
    $status ||= $STATUS_FAILEDVOTE;
    confess 'The edit is not open anymore.'
        unless $edit->status == $STATUS_OPEN;

    $self->_close($edit, sub { $self->_do_reject(shift, $status) });
}

sub cancel
{
    my ($self, $edit) = @_;
    $self->reject($edit, $STATUS_DELETED);
}

sub _close
{
    my ($self, $edit, $close_sub) = @_;
    my $status = &$close_sub($edit);
    my $query = 'UPDATE edit SET status = ?, close_time = NOW() WHERE id = ?';
    $self->c->sql->do($query, $status, $edit->id);
    $edit->adjust_edit_pending(-1) unless $edit->auto_edit;
    $edit->status($status);
}

sub insert_votes_and_notes {
    my ($self, $editor, %data) = @_;
    my @votes = @{ $data{votes} || [] };
    my @notes = @{ $data{notes} || [] };

    # Filter out approvals (they can only be entered via the approve method)
    # and admin votes (they too have their own separate mechanisms)
    @votes = grep {
        $_->{vote} != $VOTE_APPROVE &&
        $_->{vote} != $VOTE_ADMIN_APPROVE &&
        $_->{vote} != $VOTE_ADMIN_REJECT
    } @votes;

    Sql::run_in_transaction(sub {
        $self->c->model('Vote')->enter_votes($editor, \@votes);

        for my $note (@notes) {
            my $edit_id = $note->{edit_id};
            $self->c->model('EditNote')->add_note(
                $edit_id,
                {
                    editor_id => $editor->id,
                    text => $note->{edit_note},
                });
        }
    }, $self->c->sql);
}

sub get_related_entities {
    my ($self, $edit) = @_;
    my %result;
    for my $type (entities_with('edit_table')) {
        my $query = "SELECT $type FROM edit_$type WHERE edit = ?";
        $result{$type} = $self->c->sql->select_single_column_array($query, $edit->id);
    }
    return \%result;
}

sub add_link {
    my ($self, $type, $id, $edit) = @_;
    $self->sql->do("INSERT INTO edit_$type (edit, $type) VALUES (?, ?)", $edit, $id);
}

sub extend_expiration_time {
    my ($self, @ids) = @_;
    my $interval = DateTime::Format::Pg->format_interval($MINIMUM_RESPONSE_PERIOD);
    $self->sql->do('UPDATE edit SET expire_time = NOW() + interval ?
        WHERE id = any(?) AND expire_time < NOW() + interval ?', $interval, \@ids, $interval);
}

__PACKAGE__->meta->make_immutable;
no Moose;

1;

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2009 Oliver Charles

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut
