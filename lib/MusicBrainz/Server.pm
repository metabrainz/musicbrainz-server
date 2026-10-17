package MusicBrainz::Server;

use Moose;
use namespace::autoclean;

extends 'Catalyst';

use Class::Load qw( load_class );
use Data::Dumper;
use DBDefs;
use HTML::Entities ();
use HTTP::Status qw( :constants );
use JSON;
use Moose::Util qw( does_role );
use MusicBrainz::Server::Data::Utils qw(
    boolean_to_json
    datetime_to_iso8601
    generate_token
    non_empty
);
use MusicBrainz::Server::DatabaseConnectionFactory;
use MusicBrainz::Server::Entity::Util::JSON qw( to_json_array to_json_object );
use MusicBrainz::Server::Log qw( logger );
use MusicBrainz::Server::Validation qw( is_positive_integer );
use POSIX qw(SIGALRM);
use Scalar::Util qw( looks_like_number );
use Sys::Hostname;
use Try::Tiny;
use URI;
use aliased 'MusicBrainz::Server::Translation';

# Set flags and add plugins for the application
#
#         -Debug: activates the debug mode for very useful log messages
#   ConfigLoader: will load the configuration from a YAML file in the
#                 application's home directory
my @args = qw/
Session
Session::State::Cookie

Cache
Authentication
/;

our $VERSION = '0.01';

# Configure the application.
#
# Note that settings in musicbrainz.yml (or other external
# configuration file that you set up manually) take precedence
# over this when using ConfigLoader. Thus configuration
# details given here can function as a default configuration,
# with a external configuration file acting as an override for
# local deployment.
require MusicBrainz::Server::Filters;

__PACKAGE__->config(
    name => 'MusicBrainz::Server',
    default_view => 'Default',
    encoding => 'UTF-8',
    'View::Default' => {
        expose_methods => [qw(
            boolean_to_json
            comma_list
            comma_only_list
            form_to_json
        )],
        FILTERS => {
            'format_length' => \&MusicBrainz::Server::Filters::format_length,
            'format_wikitext' => \&MusicBrainz::Server::Filters::format_wikitext,
            'format_editnote' => \&MusicBrainz::Server::Filters::format_editnote,
            'locale' => \&MusicBrainz::Server::Filters::locale,
        },
        RECURSION => 1,
        TEMPLATE_EXTENSION => '.tt',
        PLUGIN_BASE => 'MusicBrainz::Server::Plugin',
        PRE_PROCESS => [
            'components/common-macros.tt',
            'components/forms.tt',
        ],
        ENCODING => 'UTF-8',
        EVAL_PERL => 1,
        COMPILE_EXT => '.ttc',
        COMPILE_DIR => '/tmp/ttc',
    },
    'Plugin::Session' => {
        cookie_name => 'musicbrainz_server_session',
        expires => DBDefs->SESSION_EXPIRE,
    },
    stacktrace => {
        enable => 1,
    },
    use_request_uri_for_path => 1,
);

if ($ENV{'MUSICBRAINZ_USE_PROXY'})
{
    __PACKAGE__->config( using_frontend_proxy => 1 );
}

unless (DBDefs->CATALYST_DEBUG) {
    # $c->debug provides its own error pages
    push @args, 'ErrorInfo';
}

{
    my $plugin_cache_opts = DBDefs->PLUGIN_CACHE_OPTIONS;
    if ($ENV{MUSICBRAINZ_RUNNING_TESTS}) {
        $plugin_cache_opts->{database} = DBDefs->VALKEY_TEST_DATABASE;
    }
    __PACKAGE__->config->{'Plugin::Cache'}{backend} = $plugin_cache_opts;
}

require MusicBrainz::Server::Authentication::Store;
require MusicBrainz::Server::Authentication::WebService::HTTPDigestCredential;
require MusicBrainz::Server::Authentication::WebService::HTTPDigestStore;
require MusicBrainz::Server::Authentication::WebService::OAuth2Credential;
require MusicBrainz::Server::Authentication::Website::OAuth2Credential;
require MusicBrainz::Server::Authentication::Website::OAuth2Store;
require MusicBrainz::Server::Authentication::Website::PasswordCredential;
require MusicBrainz::Server::Authentication::Website::RememberLoginCredential;
__PACKAGE__->config->{'Plugin::Authentication'} = {
    default_realm => DBDefs->LOCAL_ACCOUNTS_ENABLED
        ? 'website_local_account'
        : 'website_oauth',
    use_session => 0,
    realms => {
        website_local_account => {
            use_session => 1,
            credential => {
                class => '+MusicBrainz::Server::Authentication::Website::PasswordCredential',
            },
            store => {
                class => '+MusicBrainz::Server::Authentication::Store',
            },
        },
        website_oauth => {
            auto_create_user => 1,
            use_session => 1,
            credential => {
                class => '+MusicBrainz::Server::Authentication::Website::OAuth2Credential',
            },
            store => {
                class => '+MusicBrainz::Server::Authentication::Website::OAuth2Store',
            },
        },
        website_cookie_login => {
            use_session => 1,
            credential => {
                class => '+MusicBrainz::Server::Authentication::Website::RememberLoginCredential',
            },
            store => {
                class => '+MusicBrainz::Server::Authentication::Website::OAuth2Store',
            },
        },
        webservice_oauth => {
            use_session => 0,
            credential => {
                class => '+MusicBrainz::Server::Authentication::WebService::OAuth2Credential',
            },
            store => {
                class => '+MusicBrainz::Server::Authentication::Store',
            },
        },
        webservice_digest_auth => {
            use_session => 0,
            credential => {
                class => '+MusicBrainz::Server::Authentication::WebService::HTTPDigestCredential',
                type => 'digest',
                password_field => 'ha1',
                password_type => 'clear',
            },
            store => {
                class => '+MusicBrainz::Server::Authentication::WebService::HTTPDigestStore',
            },
        },
    },
};

# This bit is only required to load if we're running under a proxy
# Hence, only load it if the module has been installed.
if (eval { require Catalyst::TraitFor::Request::ProxyBase; 1}) {
    require CatalystX::RoleApplicator;
    CatalystX::RoleApplicator->import();
    __PACKAGE__->apply_request_class_roles(
        qw/
              Catalyst::TraitFor::Request::ProxyBase
          /);
}


__PACKAGE__->config->{form} = {
    no_fillin       => 1,
    pre_load_forms  => 1,
    form_name_space => 'MusicBrainz::Server::Forms',
};

if ($ENV{'MUSICBRAINZ_RUNNING_TESTS'}) {
    push @args, 'Session::Store::Dummy';

    # /static is usually taken care of by Plack or nginx, but not when running
    # as part of Test::WWW::Selenium::Catalyst, so we need Static::Simple when
    # running tests.
    push @args, 'Static::Simple';
    __PACKAGE__->config->{'Plugin::Static::Simple'} = {
        mime_types => {
            json => 'application/json; charset=UTF-8',
        },
        dirs => [ 'static' ],
        no_logs => 1,
    };
} else {
    push @args, DBDefs->SESSION_STORE;
}

if (DBDefs->STAT_TTL) {
    __PACKAGE__->config->{'View::Default'}->{'STAT_TTL'} = DBDefs->STAT_TTL;
}

if (DBDefs->CATALYST_DEBUG) {
    push @args, '-Debug';
}

if (DBDefs->USE_ETAGS) {
    push @args, 'Cache::HTTP';
}

if ($ENV{'MUSICBRAINZ_USE_TEST_DATABASE'})
{
    MusicBrainz::Server::DatabaseConnectionFactory->connector_class('MusicBrainz::Server::Test::Connector');
    warn "WARNING: Using test database schema\n";
}

{
    use MusicBrainz::Server::CatalystLogger;
    __PACKAGE__->log( MusicBrainz::Server::CatalystLogger->new( dispatch => logger() ) );
}

# Start the application
__PACKAGE__->setup(@args);

=head2 form_posted

This returns true if the request was a post request.

=cut

sub form_posted
{
    my $c = shift;

    return $c->req->method eq 'POST';
}

sub form
{
    my ($c, $stash, $form_name, %args) = @_;
    die '$c->form required $stash => $form_name as arguments' unless $stash && $form_name;
    $form_name = "MusicBrainz::Server::Form::$form_name";
    load_class($form_name);
    my $form = $form_name->new(%args, ctx => $c);
    $c->stash( $stash => $form );
    return $form;
}

has relative_uri => (
    is => 'ro',
    lazy => 1,
    isa => 'URI',
    default => sub {
        my ($self) = @_;
        my $uri = URI->new($self->req->uri->path);
        $uri->path_query($self->req->uri->path_query);
        return $uri;
    },
);

sub get_returnto_param {
    my ($c, $fallback_opt) = @_;

    my $returnto_param = $c->req->query_params->{returnto};

    if (!defined $returnto_param && defined $fallback_opt) {
        $returnto_param = $c->get_relative_uri($fallback_opt);
    }

    my $returnto = URI->new($returnto_param);

    if (
        $returnto eq '' ||
        # Check that we weren't given an external URL. Only URLs relative to
        # the current domain are allowed. Note: `scheme` is checked before
        # `authority` because some URI schemes (`data:`) do not have an
        # `authority` method.
        (
            $returnto->scheme &&
            $returnto->scheme ne $c->req->uri->scheme
        ) ||
        (
            $returnto->authority &&
            $returnto->authority ne $c->req->uri->authority
        )
    ) {
        return $c->uri_for('/');
    }

    return $returnto;
}

sub redirect_back {
    my ($c, %opts) = @_;

    my $fallback_opt = $opts{fallback};
    my $returnto = $c->get_returnto_param($fallback_opt);

    if (my $callback = $opts{callback}) {
        $callback->($returnto);
    }

    $c->res->redirect($returnto);
}

sub get_relative_uri {
    my ($c, $uri_string) = @_;

    my $uri = URI->new($uri_string);
    my $path = $uri->path_query;
    my $frag = $uri->fragment;

    $path = '/' . $path unless $path =~ /^\//;
    $path .= '#' . $frag if $frag;
    $path;
}

sub gettext  { shift; Translation->instance->gettext(@_) }
sub pgettext { shift; Translation->instance->pgettext(@_) }
sub ngettext { shift; Translation->instance->ngettext(@_) }

sub get_collator
{
    my ($self) = @_;
    return MusicBrainz::Server::Translation::get_collator(
        $self->stash->{current_language} // 'en',
    );
}

sub set_language_cookie {
    my ($c, $lang) = @_;
    $c->res->cookies->{lang} = {
        'value' => $lang,
        'path' => '/',
        'expires' => time()+31536000,
        $c->req->secure ? (
            'samesite' => 'None',
            'secure' => '1',
        ) : (),
    };
}

sub handle_unicode_encoding_exception {
    my $self = shift;

    $self->res->body('Sorry, but your request could not be decoded. Please ensure your request is encoded as UTF-8 and try again.');
    $self->res->status(HTTP_BAD_REQUEST);
}

has current_language => (
    is => 'rw',
    isa => 'Str',
    default => 'en',
);

# Set and unset translation language
sub with_translations {
    my ($c, $code) = @_;

    $_->instance->build_languages_from_header($c->req->headers)
        for qw( MusicBrainz::Server::Translation
                MusicBrainz::Server::Translation::Statistics
                MusicBrainz::Server::Translation::Countries
                MusicBrainz::Server::Translation::Scripts
                MusicBrainz::Server::Translation::Languages
                MusicBrainz::Server::Translation::Attributes
                MusicBrainz::Server::Translation::Relationships
                MusicBrainz::Server::Translation::History
                MusicBrainz::Server::Translation::Instruments
                MusicBrainz::Server::Translation::InstrumentDescriptions );

    my $cookie_lang = Translation->instance->language_from_cookie($c->request->cookies->{lang});
    $c->set_language_cookie($c->request->cookies->{lang}->value) if defined $c->request->cookies->{lang};
    my $lang = Translation->instance->set_language($cookie_lang);
    $c->current_language($lang);
    $c->model('MB')->context->current_language($lang);
    my $html_lang = MusicBrainz::Server::Translation::bcp47_tag($lang);

    $c->stash(
        current_language => $lang,
        current_language_html => $html_lang,
        use_languages => scalar @{ Translation->instance->all_languages() },
    );

    $code->();

    Translation->instance->unset_language();
}

around dispatch => sub {
    my ($orig, $c, @args) = @_;
    my $unset_beta = (defined $c->req->query_params->{unset_beta} &&
                      $c->req->query_params->{unset_beta} eq '1' &&
                      !DBDefs->IS_BETA);
    my $beta_cookie = $c->req->cookies->{beta};
    my $beta_redirect = (defined $beta_cookie &&
                         defined $beta_cookie->value &&
                         $beta_cookie->value eq 'on' &&
                         !DBDefs->IS_BETA);
    if ( $unset_beta ) {
        $c->res->cookies->{beta} = {
            'value' => '',
            'path' => '/',
            'expires' => time()-86400,
            $c->req->secure ? (
                'samesite' => 'None',
                'secure' => '1',
            ) : (),
        };
    }

    if (DBDefs->BETA_REDIRECT_HOSTNAME &&
            $beta_redirect && !$unset_beta &&
            !($c->req->uri =~ /set-beta-preference$/)) {
        my $ws = DBDefs->WEB_SERVER;
        my $new_url = $c->req->uri =~ s/$ws/DBDefs->BETA_REDIRECT_HOSTNAME/er;
        $c->res->redirect($new_url, HTTP_TEMPORARY_REDIRECT);
    } else {
        $c->with_translations(sub {
            $c->$orig(@args);
        });
    }
};

# Copy the legacy-browser cookie setting into the stash.
around dispatch => sub {
    my ($orig, $c, @args) = @_;

    my $cookie = $c->req->cookies->{'legacy-browser'};
    $c->stash->{legacy_browser} = defined $cookie && $cookie->value eq 'on';
    $c->$orig(@args);
};

# All warnings should be logged
around dispatch => sub {
    my ($orig, $c, @args) = @_;

    local $SIG{__WARN__} = sub {
        my $warning = shift;
        chomp $warning;
        $c->log->warn($c->req->method . ' ' . $c->req->uri . ' caused a warning: ' . $warning);
    };

    $c->$orig(@args);
};

my $ORIG_ENTITY_CACHE_TTL = DBDefs->can('ENTITY_CACHE_TTL');
my $ORIG_CACHE_NAMESPACE = DBDefs->can('CACHE_NAMESPACE');

before dispatch => sub {
    my ($self) = @_;

    my $ctx = $self->model('MB')->context;

    # Provide access to the Catalyst context in the data layer.
    $ctx->catalyst_context($self);

    # The mb-set-database header is added by:
    #  1) the http proxy in t/selenium.mjs
    #  2) make_jsonld_request in
    #     lib/MusicBrainz/Server/Sitemap/Incremental.pm
    # and instructs us to use the specified database instead of
    # READWRITE. We ignore the header unless USE_SET_DATABASE_HEADER
    # is also enabled.
    my $database = $self->req->headers->header('mb-set-database');
    if (DBDefs->USE_SET_DATABASE_HEADER && $database) {
        no warnings 'redefine';
        $ctx->database($database);
        $ctx->clear_connector;
        $ctx->ro_database('READONLY_' . $database);
        $ctx->clear_ro_connector;
        my $cache_namespace = DBDefs->CACHE_NAMESPACE;
        *DBDefs::CACHE_NAMESPACE = sub { $cache_namespace . $database . ':' };
        *DBDefs::ENTITY_CACHE_TTL = sub { 1 };
        # Clear any Valkey handles referencing the previous `CACHE_NAMESPACE`.
        $ctx->clear_cache_manager;
        # The Valkey store may be the same instance as the cache in development.
        $ctx->clear_store;
        # CSP script-src directives conflict with `Function` constructor calls
        # injected by babel-plugin-istanbul (unsafe-eval).
        $self->res->header('Content-Security-Policy', '');
    } else {
        # Use a fresh database connection for every request, and
        # remember to disconnect at the end.
        $ctx->connector->refresh if $ctx->has_connector;
        $ctx->ro_connector->refresh
            if $ctx->has_ro_connector && defined $ctx->ro_connector;
    }

    # Any time `TO_JSON` is called on an Entity, it may add other
    # entity data it references into the `$linked_entities` hash. This
    # must be reset per-request.
    $MusicBrainz::Server::Entity::Util::JSON::linked_entities = {};
};


after dispatch => sub {
    my ($self) = @_;

    my $ctx = $self->model('MB')->context;

    $ctx->catalyst_context(undef);
    $ctx->connector->disconnect if $ctx->has_connector;
    $ctx->ro_connector->disconnect
        if $ctx->has_ro_connector && defined $ctx->ro_connector;
    $ctx->store->disconnect;
    $ctx->cache->disconnect;

    my $database = $self->req->headers->header('mb-set-database');
    if (DBDefs->USE_SET_DATABASE_HEADER && $database) {
        no warnings 'redefine';
        # Clear the connector and database handles, so that we revert
        # back to the default (READWRITE, or READONLY for mirrors).
        $ctx->clear_connector;
        $ctx->clear_database;
        $ctx->clear_ro_connector;
        $ctx->clear_ro_database;
        $ctx->clear_cache_manager;
        $ctx->clear_store;
        *DBDefs::CACHE_NAMESPACE = $ORIG_CACHE_NAMESPACE;
        *DBDefs::ENTITY_CACHE_TTL = $ORIG_ENTITY_CACHE_TTL;
    }

    $MusicBrainz::Server::Entity::Util::JSON::linked_entities = undef;
};

# Timeout long running requests
around dispatch => sub {
    my ($orig, $c, @args) = @_;

    my $max_request_time = DBDefs->DETERMINE_MAX_REQUEST_TIME($c->req);

    if (
        defined($max_request_time) &&
        (!looks_like_number($max_request_time) || $max_request_time < 0)
     ) {
        $c->log->warn(
            'DETERMINE_MAX_REQUEST_TIME did not return a valid number: ' .
            Dumper($max_request_time),
        );
        $max_request_time = undef;
    }

    if (defined($max_request_time) && $max_request_time > 0) {
        alarm($max_request_time);

        my $action = POSIX::SigAction->new(sub {
            my $context = $c->model('MB')->context;
            if (my $sth = $context->sql->sth) {
                $sth->cancel;
            }
            MusicBrainz::Server::Exceptions::GenericTimeout->throw(
                $c->req->method . ' ' . $c->req->uri .
                " took more than $max_request_time seconds",
            );
        });
        $action->safe(1);
        POSIX::sigaction(SIGALRM, $action);
    }

    $c->model('MB')->context->max_request_time($max_request_time);

    $c->$orig(@args);

    alarm(0);
};

around 'finalize_error' => sub {
    my $orig = shift;
    my $c = shift;
    my @args = @_;

    $c->with_translations(sub {
        my $errors = $c->error;

        my $timed_out = 0;
        $timed_out = 1
            if scalar @$errors == 1 && blessed $errors->[0]
                && does_role($errors->[0], 'MusicBrainz::Server::Exceptions::Role::Timeout');

        # don't send timeouts to Sentry (log instead)
        local $Catalyst::Plugin::ErrorInfo::suppress_sentry = 1
            if $timed_out;

        $c->$orig(@args);

        if (!$c->debug && scalar @{ $c->error }) {
            try { $c->stash->{hostname} = hostname; } catch {};
            $c->stash(
                component_path => $timed_out
                    ? 'main/error/TimeoutError'
                    : 'main/error/Error500',
                component_props => {
                    $c->stash->{edit} ? (edits => [ $c->stash->{edit}->TO_JSON ]) : (),
                    formattedErrors => $c->stash->{formatted_errors},
                    hostname => $c->stash->{hostname},
                    useLanguages => boolean_to_json($c->stash->{use_languages}),
                },
                current_view => 'Node',
            );
            $c->clear_errors;
            if ($c->stash->{error_body_in_stash}) {
                $c->res->{body} = $c->stash->{body};
                $c->res->{status} = $c->stash->{status};
            } else {
                $c->view->process($c);
                # Catalyst::Engine::finalize_error unsets $c->encoding. [1]
                # We're rendering our own error page here, not using theirs,
                # so set it back to UTF-8.
                #
                # (This issue doesn't manifest when the `ErrorInfo` plugin is
                # active, because that implements a new `finalize_error`.)
                #
                # [1] https://github.com/perl-catalyst/catalyst-runtime/
                #     blob/5757858/lib/Catalyst/Engine.pm#L253-L259
                $c->encoding('UTF-8');
                $c->res->{status} = $timed_out
                    ? HTTP_SERVICE_UNAVAILABLE
                    : HTTP_INTERNAL_SERVER_ERROR;
            }
        }
    });
};

sub try_get_session {
    my ($c, $key) = @_;
    return $c->sessionid ? $c->session->{$key} : undef;
}

around make_session_cookie => sub {
    my ($orig, $self, $sid, %attrs) = @_;

    my $cookie = $self->$orig($sid, %attrs);
    $cookie->{samesite} = 'Lax';
    $cookie->{secure} = 1 if $self->req->secure;
    return $cookie;
};

# Catalyst::Plugin::Session will by default throw an error if the request
# contains an invalid session ID cookie (musicbrainz_server_session).
# So we override `get_session_id` such that the plugin never sees invalid IDs
# at all.  This prevents external requests from triggering 502s simply by
# setting the session cookie to a garbage value.
around get_session_id => sub {
    my ($orig, $self, @args) = @_;
    my $sid = $self->$orig(@args);
    if (non_empty($sid)) {
        if ($self->validate_session_id($sid)) {
            return $sid;
        } else {
            $sid = HTML::Entities::encode_entities($sid);
            my $err = "Invalid session ID '$sid'";
            $self->log->error($err);
            $self->res->status(HTTP_BAD_REQUEST);
            $self->res->content_type('text/plain; charset=utf-8');
            $self->res->body($err);
        }
    }
    return;
};

has json => (
    is => 'ro',
    default => sub {
        return JSON->new->allow_blessed->convert_blessed;
    },
);

has json_canonical => (
    is => 'ro',
    default => sub {
        return JSON->new->allow_blessed->canonical->convert_blessed;
    },
);

has json_canonical_utf8 => (
    is => 'ro',
    default => sub {
        return JSON->new->allow_blessed->canonical->convert_blessed->utf8;
    },
);

has json_utf8 => (
    is => 'ro',
    default => sub {
        return JSON->new->allow_blessed->convert_blessed->utf8;
    },
);

sub form_posted_and_valid {
    my ($self, $form, $params) = @_;

    return 0 unless $self->form_posted;
    return $self->form_submitted_and_valid($form, $params);
}

sub form_submitted_and_valid {
    my ($self, $form, $params) = @_;

    $params = $self->req->params
        unless defined $params;

    return 0 unless
        %{$params} &&
        $form->process(params => $params) &&
        $form->has_params;

    return 1;
}

sub get_csrf_token {
    my ($self, $session_key) = @_;

    my $existing_token;
    if (defined $session_key) {
        $existing_token = delete $self->session->{$session_key};
    }
    return $existing_token;
}

sub generate_csrf_token {
    my ($self) = @_;

    my $session_key = 'csrf_token:' . generate_token();
    my $token = generate_token();
    $self->session->{$session_key} = $token;
    $self->session_expire_key($session_key, 600); # 10 minutes
    return ($session_key, $token);
}

sub set_csp_headers {
    my ($self) = @_;

    return if defined $self->res->header('Content-Security-Policy');

    my $globals_script_nonce = generate_token();
    $self->stash->{globals_script_nonce} = $globals_script_nonce;

    # CSP headers are generally only added where SecureForm is also used:
    # account and admin-related forms. So there's no need to account for
    # external origins like coverartarchive.org, archive.org, etc. here,
    # as those are used on entity pages which don't have a CSP.
    # Userscripts should continue to work for the same reason:
    # edit and entity pages are unaffected. Avoid using the
    # SecureForm attribute in those places.
    my @csp_script_src = (
        'script-src',
        q('self'),
        qq('nonce-$globals_script_nonce'),
        'staticbrainz.org',
        'static.metabrainz.org',
    );

    my @csp_style_src = (
        'style-src',
        q('self'),
        'staticbrainz.org',
        'static.metabrainz.org',
    );

    my @csp_img_src = (
        'img-src',
        q('self'),
        'data:',
        'staticbrainz.org',
        'static.metabrainz.org',
    );

    my @csp_frame_src = ('frame-src', q('self'));

    $self->res->header(
        # X-Frame-Options is obsoleted by `frame-ancestors` on the
        # Content-Security-Policy header; user agents that support
        # the latter should ignore X-Frame-Options.
        'X-Frame-Options' => 'DENY',
        'Content-Security-Policy' => (
            q(default-src 'self'; frame-ancestors 'none'; ) .
            (join '; ', map { join ' ', @{$_} } (
                \@csp_script_src,
                \@csp_style_src,
                \@csp_img_src,
                \@csp_frame_src,
            ))
        ),
    );
}

sub is_cross_origin {
    my $self = shift;

    my $origin = $self->req->header('Origin');
    return 0 unless defined $origin;

    my $mb_origin = DBDefs->SSL_REDIRECTS_ENABLED
        ? ('https://' . DBDefs->WEB_SERVER_SSL)
        : ('http://' . DBDefs->WEB_SERVER);

    return $origin ne $mb_origin;
}

sub unsanitized_editor_json {
    my ($self, $editor) = @_;

    my $json = $editor->_unsanitized_json;

    if ($self->user_exists) {
        my $active_user = $self->user;

        if ($editor->id == $active_user->id) {
            my $birth_date = $editor->birth_date;
            if ($birth_date) {
                $json->{birth_date} = {
                    year => $birth_date->year,
                    month => $birth_date->month,
                    day => $birth_date->day,
                };
            }
            $json->{email} = $editor->email;
        } elsif ($active_user->is_account_admin) {
            $json->{email} = $editor->email;
        }
    }

    return $json;
}

sub TO_JSON {
    my $self = shift;

    # Whitelist of keys that we use in the templates.
    my @stash_keys = qw(
        artist_credit
        artist_credit_field
        can_delete
        collaborative_collections
        commons_image
        containment
        current_isrcs
        current_iswcs
        current_language
        current_language_html
        entity
        event_artwork
        event_artwork_count
        genre_map
        globals_script_nonce
        jsonld_data
        last_replication_date
        more_tags
        new_edit_notes_mtime
        number_of_collections
        number_of_revisions
        own_collections
        release_artwork
        release_artwork_count
        release_cdtoc_count
        seeded_relationships
        seeded_release_data
        series_ordering_types
        server_details
        server_languages
        source_entity
        subscribed
        to_merge
        top_tags
        user_tags
    );

    my @boolean_stash_keys = qw(
        current_action_requires_auth
        hide_merge_helper
        legacy_browser
        makes_no_changes
        new_edit_notes
        noindex
        overlong_string
        within_dialog
    );

    my %stash;
    for (@stash_keys) {
        $stash{$_} = $self->stash->{$_} if exists $self->stash->{$_};
    }

    for (@boolean_stash_keys) {
        $stash{$_} = boolean_to_json($self->stash->{$_})
            if exists $self->stash->{$_};
    }

    if (my $entity = delete $stash{entity}) {
        if (ref($entity) =~ /^MusicBrainz::Server::Entity::/) {
            $stash{entity} = $entity->TO_JSON;
        }
    }

    # convert DateTime objects to iso8601-formatted strings
    if (my $date = $stash{last_replication_date}) {
        $stash{last_replication_date} = datetime_to_iso8601($date);
    }

    # Limit server_languages data to what's needed, since the complete output
    # is very large.
    if (my $server_languages = delete $stash{server_languages}) {
        my @server_languages = map {
            my $lang = $_;
            { name => $lang->[0],
              map { $_ => $lang->[1]->{$_} } qw( id native_language native_script native_territory ) }
        } @{$server_languages};
        $stash{server_languages} = \@server_languages;
    }

    if (my $server_details = delete $stash{server_details}) {
        $stash{alert} = $server_details->{alert};
        $stash{alert_mtime} = $server_details->{alert_mtime};
    }

    if (my $to_merge = delete $stash{to_merge}) {
        $stash{to_merge} = to_json_array($to_merge);
    }

    if (my $release_artwork = delete $stash{release_artwork}) {
        $stash{release_artwork} = to_json_object($release_artwork);
    }

    if (my $event_artwork = delete $stash{event_artwork}) {
        $stash{event_artwork} = to_json_object($event_artwork);
    }

    if (my $artist_credit = delete $stash{artist_credit}) {
        $stash{artist_credit} = to_json_object($artist_credit);
    }

    my $req = $self->req;
    my %headers;
    for my $name ($req->headers->header_field_names) {
        $headers{lc($name)} = $req->headers->header($name);
    }

    $stash{has_content_security_policy} = boolean_to_json(
        non_empty($self->res->header('Content-Security-Policy')),
    );

    my $session = $self->session;
    if ($session) {
        my $tport = $session->{tport};
        my $merger = $session->{merger};

        $session = {};
        if (is_positive_integer($tport)) {
            $session->{tport} = $tport + 0;
        }
        if (defined $merger) {
            $session->{merger} = $merger->TO_JSON;
        }
    }

    return {
        action => {
            name => $self->action->name,
        },
        user => (
            $self->user_exists
                ? $self->unsanitized_editor_json($self->user)
                : undef
        ),
        user_exists => boolean_to_json($self->user_exists),
        debug => boolean_to_json($self->debug),
        relative_uri => '' . $self->relative_uri,
        req => {
            body_params => $req->body_params,
            headers => \%headers,
            method => uc($req->method),
            query_params => $req->query_params,
            secure => boolean_to_json($req->secure),
            uri => '' . $req->uri,
        },
        stash => \%stash,
        sessionid => scalar($self->sessionid),
        session => $session,
        flash => $self->flash,
    };
}

=head1 NAME

MusicBrainz::Server - Catalyst-based MusicBrainz server

=head1 SYNOPSIS

    script/musicbrainz_server.pl

=head1 COPYRIGHT AND LICENSE

Copyright (C) 2012 MetaBrainz Foundation
Copyright (C) 2008 Oliver Charles
Copyright (C) 2009 Lukas Lalinsky

This file is part of MusicBrainz, the open internet music database,
and is licensed under the GPL version 2, or (at your option) any
later version: http://www.gnu.org/licenses/gpl-2.0.txt

=cut

1;
