/*
 * @flow strict
 * Copyright (C) 2021 MetaBrainz Foundation
 *
 * This file is part of MusicBrainz, the open internet music database,
 * and is licensed under the GPL version 2, or (at your option) any
 * later version: http://www.gnu.org/licenses/gpl-2.0.txt
 */

import * as React from 'react';

import linkedEntities from '../../common/linkedEntities.mjs';
import {keyBy} from '../../common/utility/arrays.js';
import sleep from '../../common/utility/sleep.js';
import {
  exportLinkAttributeTypeInfo,
  exportLinkTypeInfo,
} from '../../relationship-editor/utility/exportTypeInfo.js';

const typeInfoPromises = new Map<string, Promise<void>>();
const loadedTypeInfo = new Set<string>();

type LoadableEntityTypeT =
  | 'language'
  | 'link_attribute_type'
  | 'link_type'
  | 'series_type'
  | 'work_type';

export default function withLoadedTypeInfo<Config extends {...}>(
  WrappedComponent: component(...Config),
  typeInfoToLoad: ReadonlySet<LoadableEntityTypeT>,
): component(...Config) {
  const ComponentWrapper = (props: Config) => {
    const [isLoading, setLoading] = React.useState<boolean>(true);

    const [
      typeInfoLoadErrors,
      setTypeInfoLoadErrors,
    ] = React.useState<ReadonlyArray<string>>([]);

    const loadingCanceledRef = React.useRef<boolean>(false);

    const loadTypeInfo = React.useCallback(async function (
      typeName: LoadableEntityTypeT,
    ) {
      const fetchUrl = '/ws/js/type-info/' + typeName;

      const response = await fetch(fetchUrl);

      if (!response.ok) {
        throw new Error(
          'Got a ' + String(response.status) + ' fetching ' +
          fetchUrl,
        );
      }

      const responseJson: {
        // $FlowFixMe[unclear-type]
        readonly [listName: string]: Array<any>,
      } = await response.json();
      const typeInfo = responseJson[typeName + '_list'];

      match (typeName) {
        'language' => {
          linkedEntities.language = Object.fromEntries(
            keyBy(typeInfo, language => language.id),
          );
        }
        'link_attribute_type' => {
          exportLinkAttributeTypeInfo(typeInfo);
        }
        'link_type' => {
          exportLinkTypeInfo(typeInfo);
        }
        'series_type' => {
          linkedEntities.series_type = Object.fromEntries(
            keyBy(typeInfo, type => type.id),
          );
        }
        'work_type' => {
          linkedEntities.work_type = Object.fromEntries(
            keyBy(typeInfo, type => type.id),
          );
        }
      }

      loadedTypeInfo.add(typeName);
    }, []);

    const loadAllTypeInfo = React.useCallback(async function () {
      for (const typeName of typeInfoToLoad) {
        if (loadingCanceledRef.current) {
          break;
        }

        if (loadedTypeInfo.has(typeName)) {
          continue;
        }

        let typeInfoPromise = typeInfoPromises.get(typeName);
        if (typeInfoPromise == null) {
          typeInfoPromise = loadTypeInfo(typeName);
          typeInfoPromises.set(typeName, typeInfoPromise);
          try {
            await typeInfoPromise;
          } finally {
            // Drop failed loads too, so a later retry fetches again.
            typeInfoPromises.delete(typeName);
          }
        } else {
          await typeInfoPromise;
          await sleep(500);
        }
      }

      setLoading(false);
    }, [loadTypeInfo]);

    const handleLoadError = React.useCallback((error: Error) => {
      setTypeInfoLoadErrors(errors => [...errors, error.message]);
    }, []);

    React.useEffect(() => {
      loadingCanceledRef.current = false;

      loadAllTypeInfo().catch(handleLoadError);

      return () => {
        loadingCanceledRef.current = true;
      };
    }, [handleLoadError, loadAllTypeInfo]);

    const retryLoadingTypeInfo = React.useCallback(() => {
      setTypeInfoLoadErrors([]);
      loadAllTypeInfo().catch(handleLoadError);
    }, [handleLoadError, loadAllTypeInfo]);

    return (
      isLoading ? (
        typeInfoLoadErrors.length ? (
          <ul className="errors">
            {typeInfoLoadErrors.map((error, index) => (
              <li key={index}>{error}</li>
            ))}
            <li>
              <button onClick={retryLoadingTypeInfo} type="button">
                {l('Try again')}
              </button>
            </li>
          </ul>
        ) : (
          <p className="loading-message">
            {l('Loading...')}
          </p>
        )
      ) : (
        <WrappedComponent {...props} />
      )
    );
  };

  return ComponentWrapper;
}

export function withLoadedTypeInfoForRelationshipEditor<Config extends {...}>(
  WrappedComponent: component(...Config),
  extraTypeInfoToLoad?: ReadonlyArray<LoadableEntityTypeT> = [],
): component(...Config) {
  return withLoadedTypeInfo(
    WrappedComponent,
    new Set([
      'link_attribute_type',
      'link_type',
      'series_type',
      ...extraTypeInfoToLoad,
    ]),
  );
}
