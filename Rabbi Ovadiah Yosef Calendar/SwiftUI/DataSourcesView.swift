//
//  DataSourcesView.swift
//  Rabbi Ovadiah Yosef Calendar
//
//  The credits for the data behind the weather, terrain and haze zmanim, with the wording and licence each source asks for.
//  Kept in step with the website's credits (_includes/credits.md) and the refraction server's README ("Data credits").
//

import SwiftUI

struct DataSourcesView: View {

    private struct Source: Identifiable {
        /// The source's own name or required credit line, shown as written (not translated).
        let name: String
        /// What the app uses it for (translated).
        let use: LocalizedStringKey
        /// The licence or attribution notice the source requires, shown as written.
        var notice: String? = nil
        var link: String? = nil
        var id: String { name }
    }

    private struct SourceGroup: Identifiable {
        let title: LocalizedStringKey
        let systemImage: String
        let sources: [Source]
        var id: String { systemImage }
    }

    private static let year = Calendar(identifier: .gregorian).component(.year, from: Date())

    private let groups: [SourceGroup] = [
        SourceGroup(title: "Zmanim Server", systemImage: "server.rack", sources: [
            Source(name: "ROYZmanim refraction server (Zemaneh Shamayim)",
                   use: "Terrain horizons, visible sunrise, the air along the Sun's path and the haze calibration",
                   link: "https://github.com/Zemaneh-Yosef/zemaneh-shamayim"),
            Source(name: "Rabbi Chaim Keller – ChaiTables",
                   use: "The visible sunrise research the server is built on, the Jerusalem 10 m terrain model and observed sunrises",
                   link: "https://www.chaitables.com"),
        ]),
        SourceGroup(title: "Weather & Atmosphere", systemImage: "cloud.sun", sources: [
            Source(name: "Weather data by Open-Meteo.com",
                   use: "Forecast, archive, marine and air-quality data",
                   notice: "CC BY 4.0",
                   link: "https://open-meteo.com"),
            Source(name: "DWD ICON, ECCC GEM, NOAA GFS and HRRR",
                   use: "The national weather models Open-Meteo serves",
                   link: "https://open-meteo.com/en/docs"),
            Source(name: "ERA5, Copernicus Climate Change Service (C3S)",
                   use: "Past weather for the climate normals, via Open-Meteo",
                   notice: "Contains modified Copernicus Climate Change Service information \(DataSourcesView.year). Neither the European Commission nor ECMWF is responsible for any use that may be made of the Copernicus information or data it contains.",
                   link: "https://climate.copernicus.eu"),
            Source(name: "CAMS, Copernicus Atmosphere Monitoring Service",
                   use: "Aerosol (haze) data, via Open-Meteo",
                   notice: "Contains modified Copernicus Atmosphere Monitoring Service information \(DataSourcesView.year). Neither the European Commission nor ECMWF is responsible for any use that may be made of the Copernicus information or data it contains.",
                   link: "https://atmosphere.copernicus.eu"),
            Source(name: "NOAA / NCEP",
                   use: "GFS and GEFS forecasts, and the GEFS aerosol forecast from NOAA AOML",
                   link: "https://www.noaa.gov"),
            Source(name: "NCEP/NCAR Reanalysis 1",
                   use: "Climate of the air where there is no forecast",
                   notice: "NCEP/NCAR Reanalysis data provided by the NOAA PSL, Boulder, Colorado, USA, from their website at https://psl.noaa.gov",
                   link: "https://psl.noaa.gov"),
            Source(name: "National Weather Service and NOAA NCEI",
                   use: "US forecast grids and climate normals",
                   link: "https://www.weather.gov"),
            Source(name: "AERONET (NASA GSFC)",
                   use: "Aerosol observations that calibrate the haze forecast",
                   notice: "We thank the AERONET principal investigators and their staff for establishing and maintaining the sites used.",
                   link: "https://aeronet.gsfc.nasa.gov"),
        ]),
        SourceGroup(title: "Elevation & Terrain", systemImage: "map", sources: [
            Source(name: "NASA SRTM and USGS 3DEP",
                   use: "Elevation, via the Terrain Tiles open dataset on AWS (Mapzen)",
                   link: "https://registry.opendata.aws/terrain-tiles/"),
            Source(name: "Sentinel-2 cloudless – s2maps.eu by EOX IT Services GmbH",
                   use: "Satellite imagery of the terrain on the Netz countdown",
                   notice: "Contains modified Copernicus Sentinel data 2016",
                   link: "https://s2maps.eu"),
            Source(name: "Natural Resources Canada – MRDEM and HRDEM",
                   use: "Elevation in Canada",
                   notice: "Contains information licensed under the Open Government Licence – Canada.",
                   link: "https://natural-resources.canada.ca"),
            Source(name: "FABDEM V1-2, Hawker et al. 2022, University of Bristol",
                   use: "Bare-earth elevation (buildings and trees removed)",
                   notice: "CC BY-NC-SA 4.0, non-commercial use only. Contains modified Copernicus Service information."),
            Source(name: "ALOS World 3D-30m (AW3D30)",
                   use: "Elevation, via OpenTopography",
                   notice: "© JAXA",
                   link: "https://www.eorc.jaxa.jp/ALOS/en/aw3d30/"),
            Source(name: "ESA WorldCover 2021",
                   use: "Land cover, to tell forest and buildings from the ground",
                   notice: "© ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data (2021) processed by ESA WorldCover consortium. CC BY 4.0.",
                   link: "https://esa-worldcover.org"),
            Source(name: "IGN – RGE ALTI",
                   use: "Fine elevation in France",
                   notice: "Licence Ouverte / Etalab 2.0",
                   link: "https://geoservices.ign.fr/rgealti"),
            Source(name: "DeltaDTM v1.1, Pronk et al. 2024 (Deltares)",
                   use: "Coastal elevation",
                   notice: "CC BY 4.0. Pronk, M. et al. (2024), DeltaDTM: a global coastal digital terrain model, Scientific Data 11, 273. Via 4TU.ResearchData."),
        ]),
        SourceGroup(title: "Light Pollution & Sky", systemImage: "moon.stars", sources: [
            Source(name: "Falchi, F. et al. (2016), The New World Atlas of Artificial Night Sky Brightness",
                   use: "How bright the night sky is, for nightfall by the haze",
                   notice: "GFZ Data Services, doi:10.5880/GFZ.1.4.2016.001. CC BY-NC 4.0, non-commercial use only. Via astertaylor/halakhic_calc.",
                   link: "https://doi.org/10.5880/GFZ.1.4.2016.001"),
            Source(name: "Globe at Night, NSF NOIRLab",
                   use: "Sky brightness readings",
                   notice: "CC BY 4.0",
                   link: "https://globeatnight.org"),
            Source(name: "Kyba, C. C. M. et al. (2023), Science 379, 265; Bará, S. et al. (2022), arXiv:2202.07526",
                   use: "The growth of skyglow, and the average sky against the zenith"),
            Source(name: "Israel Nature and Parks Authority",
                   use: "Ramon Crater sky readings"),
        ]),
        SourceGroup(title: "Places & Boundaries", systemImage: "mappin.and.ellipse", sources: [
            Source(name: "© OpenStreetMap contributors",
                   use: "Place search (Nominatim) and boundaries (Geofabrik extract)",
                   notice: "ODbL",
                   link: "https://www.openstreetmap.org/copyright"),
            Source(name: "GeoNames",
                   use: "Place search and elevation",
                   notice: "CC BY 4.0",
                   link: "https://www.geonames.org"),
            Source(name: "Neighbourhood and area boundaries",
                   use: "The areas that share one visible sunrise",
                   notice: "NYC Department of City Planning; Los Angeles Times \"Mapping L.A.\"; US Census Bureau TIGER/Line; Israel Central Bureau of Statistics; Israel Ministry of Interior (OpenStreetMap, ODbL); Statistics Canada (Open Government Licence – Canada); geoBoundaries (CC BY 4.0); the open-data cities of Toronto, Ottawa, Hamilton, Calgary, Edmonton, Winnipeg, Halifax and Montréal (CC BY 4.0), and Chicago, Houston, Dallas, Phoenix, San Diego, Austin, Seattle and Baltimore.",
                   link: "https://www.geoboundaries.org"),
        ]),
    ]

    var body: some View {
        List {
            Section {
                Text("The weather, terrain and haze zmanim are computed from these sources. Thank you to each of them.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(groups) { group in
                Section {
                    ForEach(group.sources) { source in
                        row(source)
                    }
                } header: {
                    Label(group.title, systemImage: group.systemImage).textCase(nil)
                }
            }
        }
        .navigationTitle("Data Sources")
    }

    @ViewBuilder
    private func row(_ source: Source) -> some View {
        if let link = source.link, let url = URL(string: link) {
            Link(destination: url) {
                HStack {
                    details(source)
                    Spacer()
                    Image(systemName: "arrow.up.right.square")
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                }
            }
        } else {
            details(source)
        }
    }

    private func details(_ source: Source) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: source.name)
                .foregroundColor(.primary)
            Text(source.use)
                .font(.footnote)
                .foregroundColor(.secondary)
            if let notice = source.notice {
                Text(verbatim: notice)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    NavigationView {
        DataSourcesView()
    }
}
